<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="brand/wordmark-dark.png">
    <img src="brand/wordmark.png" alt="Aere Keyboard" width="320">
  </picture>
</p>

<p align="center">
  <b>A dictation keyboard for iPhone: say it messy, send it clean, and by default nothing leaves your phone.</b><br>
  <sub>iOS 18+ · Swift · SwiftUI · on-device speech · GPLv3</sub>
</p>

<p align="center">
  <img src="marketing/app-store-screenshots/iphone-6.3/01-dictate-in-any-app.png" alt="Dictating in Messages with Aere: live ink scribble in the keyboard bar, words landing in the field" width="320">
</p>

Aere is a third-party iOS keyboard with **inline dictation in every app**. Tap the mic in the suggestion bar, talk, and your words appear right where you are typing, in Messages, Mail, Notes or anywhere else. Speech is turned into text on your iPhone, cleaned up on your iPhone, and corrected on your iPhone. There is no account, no analytics and no server of ours. If you like, bring your own API key for cleanup: then your dictated text, never your voice, goes to the provider you chose.

It is also a full keyboard (autocorrect, predictions, swipe, emoji, six languages) tuned for iPhone Duo, and everything unique to Aere is drawn in its **Scribble** style: ink outlines, hard checker shadows, dot-grid paper and one red accent used like a text cursor.

> The app is [on the App Store and TestFlight](https://testflight.apple.com/join/S5NNvTRe), the way to install it for most people. You can also [sign and install an .ipa yourself](docs/sideloading.md). The website is [aere.sanskar.dev](https://aere.sanskar.dev). Community chat is on the [Aere Discord](https://discord.gg/uMwEbeAF6b).

---

## ✎ Say it messy, send it clean

Aere removes the ums and uhs and follows your changes of mind: *"let's meet at 5, actually 6"* becomes *"Let's meet at 6."* Say the punctuation (*"question mark"*, *"new line"*, *"laughing emoji"*), and times and lists come out formatted (*"five thirty"* → 5:30). Pick a style from polished to casual. **Undo Cleanup** always brings back exactly what you said.

<p align="center"><img src="docs/media/dictate.gif" alt="Dictating \"um, so, dinner at five... actually, nevermind, six?\" and getting \"Dinner at six?\"" width="50%"></p>

## ✎ Edit with your voice

Say *"delete that"* or *"send"*. Say *"change Saturday to Sunday"* or *"make it shorter"* and Aere edits what you wrote. Double-tap the mic for an open mic: talk with pauses and say *"stop"* when you are done.

<p align="center"><img src="docs/media/punctuation.gif" alt="Saying \"no way, question mark, laughing emoji\" and getting \"No way? 😂\"" width="50%"></p>

## ✎ Never lose a dictation

If your phone locks or you switch apps mid-sentence, what you said is kept and offered back to paste. Cancelled a long dictation by mistake? **Undo** brings it back. You can also dictate from the Action button, Control Center, the Lock Screen or Siri, and your words wait in the keyboard, ready to paste.

## ✎ A full keyboard, too

<p align="center"><img src="docs/media/typing.gif" alt="Typing \"On my way see you soon\" with next-word predictions" width="50%"></p>

- Autocorrect and next-word predictions that run on the device, from a small n-gram model plus a tiny Core ML next-word network.
- Slide to type, hold the space bar to move the cursor (up and down too), slide left from delete to erase whole words.
- **Fix**: after a sentence with a slip, one tap corrects it, with Undo. Writing Tools, Scan Text from a photo, clipboard history, an editing panel and one-handed mode live in the ••• menu.
- Emoji by name (`:smile`) or by meaning (*"celebrate"* offers 🎉).
- **Six languages**: English, Spanish, French, German and Portuguese, each with its own layout, accents, autocorrect and predictions, and Telugu typed in English letters. Turn on two and type in both; dictation hears two as well, except Telugu.
- **Made for iPhone Duo**: unfolded, a full-size or split keyboard. Turn on Key Flicks to pull a key down for the number or symbol above it.

<p align="center"><img src="docs/media/duo-unfolded.gif" alt="Dictating on the unfolded iPhone Duo" width="88%"></p>
<p align="center"><img src="docs/media/duo-closed.gif" alt="Dictating on the closed iPhone Duo cover screen" width="50%"></p>

- **Drawn by hand**: Paper, Ink, Red, Blue or Green keys, or keep the classic look. The bottom row is yours to reorder and resize:

<p align="center"><img src="docs/media/bottom-row.gif" alt="Reordering and resizing the bottom-row keys in the app" width="30%"></p>

## ✎ Private by design

- No account, no ads, no analytics, no tracking. By default the keyboard sends nothing anywhere.
- Dictation, cleanup and corrections run on the device. Cleanup, Fix and Writing Tools use Apple's on-device Foundation Models.
- **Your own key, if you want one**: Groq, Cerebras or OpenRouter can do the cleanup instead. Off by default. The dictated text, with your My Words replacements and spellings in it, goes straight from the phone to that provider under its terms, never to us, and never from Incognito or password fields. So does what you clean up in the app's Try It. The key stays in the iPhone's Keychain, and the phone takes over whenever the provider can't answer.
- Typing works without Full Access. Dictation needs Full Access and the microphone, and the microphone is used only while you dictate.
- Incognito stops Aere from learning while it is on, and so does every password, code and card field Aere can recognise.
- Save What You Copy is off unless you turn it on. It leaves out what looks like a password, but can miss one.

The privacy policy is at [aere.sanskar.dev/privacy](https://aere.sanskar.dev/privacy).

---

## How it works

Apple blocks iOS keyboard extensions from opening `AVAudioEngine` directly. Aere records through a tiny `WKWebView` inside the keyboard instead, using `getUserMedia`, so WebKit captures the microphone in Apple's own GPU process. The audio then feeds an on-device recogniser: Apple's `SpeechAnalyzer`, or NVIDIA Parakeet TDT running on the Neural Engine through [FluidAudio](https://github.com/FluidInference/FluidAudio) (a one-time 464 MB download, optional). No audio or text leaves the iPhone.

<p align="center"><img src="docs/architecture.svg" alt="Traditional app-switch dictation compared with Aere's in-keyboard web view capture" width="92%"></p>

The clips above are real simulator recordings (dictation audio is injected text-to-speech through a debug-only hook, since the Simulator has no speech models), turned into GIFs by `tools/make-readme-media.sh`.

The deeper write-ups are in [`docs/`](docs/): [`keyboard-tech-approaches.md`](docs/keyboard-tech-approaches.md), [`performance.md`](docs/performance.md), the [`research/`](docs/research/) notes behind each feature, and an illustrated tour in [`docs/guide/`](docs/guide/).

## Repository layout

| Path | What is in it |
|---|---|
| `Aere/` | The containing SwiftUI app: setup, lessons, settings, dictation outside the keyboard. |
| `AereKeyboard/` | The keyboard extension: layout, autocorrect, predictions, dictation engines, the ink UI. |
| `AereWidgets/` | Control Center / Lock Screen control and the Live Activity. |
| `Shared/` | Code compiled into every target (App Group config, dictation words, key colours). |
| `AereKeyboardTests/`, `AereKeyboardUITests/` | Unit and simulator end-to-end tests. |
| `brand/` | The logo and wordmark, generated by `tools/make-icon.swift` (see [`brand/README.md`](brand/README.md)). |
| `marketing/` | App Store listing text, screenshots and the launch video. |
| `website/` | The static site at aere.sanskar.dev. |
| `tools/`, `scripts/` | Data and model generators, the verification gate, the TestFlight and `.ipa` scripts. |

## Build it yourself

You need a Mac with a current Xcode and an iPhone (or the iOS Simulator; Apple's speech models do not run in the Simulator, so test dictation on a device).

1. Clone and open the project:
   ```bash
   git clone https://github.com/sskarz/aere-keyboard.git
   cd aere-keyboard
   open Aere.xcodeproj
   ```
2. Under **Signing & Capabilities**, pick your own Apple Developer team for the `Aere`, `AereKeyboard` and `AereWidgets` targets. Change the bundle ID prefix (`com.sanskarthapa.aere`) and the App Group (`group.com.sanskarthapa.aere`) to your own in `Shared/AppGroupConfig.swift`, the `.entitlements` files and the project settings.
3. Run `Aere` on your iPhone and follow the onboarding. It opens Settings, explains Full Access, and asks for Microphone and Speech Recognition.
4. Add the keyboard: **Settings → General → Keyboard → Keyboards → Add New Keyboard… → Aere Keyboard**, then turn on **Allow Full Access**.
5. Open any text field, switch with the globe key and tap the mic.

To build for the Simulator without signing:

```bash
xcodebuild -project Aere.xcodeproj -scheme Aere -configuration Debug \
  -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
```

Signed simulator builds are needed for tests that use both the app and the keyboard, because an unsigned build drops the App Group entitlement.

## Tests

`scripts/verify.sh <duo-simulator-udid> <iphone-simulator-udid>` is the gate: the unit tests once, then the UI suite on iPhone Duo (unfolded and closed) and a regular iPhone, then a device build. `scripts/prepare-sim.sh` sets up a simulator with the keyboard enabled. [`CLAUDE.md`](CLAUDE.md) and [`GEMINI.md`](GEMINI.md) hold the working notes, gotchas and hardware findings for people (and coding agents) changing the code.

## Contributing

Issues and pull requests are welcome. Please run the verification gate before opening a PR, and keep the keyboard free of analytics, and of network code other than the cleanup with the person's own key, which is off until they turn it on (`AereKeyboard/OwnKeyCleaner.swift`): that promise is the point of the project. For questions, feedback or discussion, join the [official Aere Discord](https://discord.gg/uMwEbeAF6b) — the shared community for Aere Keyboard, Aere Browser and other Aere products. Security issues: see [`SECURITY.md`](SECURITY.md).

## Licence

Aere Keyboard is free software under the [GNU General Public License v3.0](LICENSE). Third-party code, data and models, and their licences, are listed in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md). The name "Aere", the logo and the app icon are not covered by the GPL; see [`TRADEMARKS.md`](TRADEMARKS.md).
