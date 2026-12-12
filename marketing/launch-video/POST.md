# X launch thread (draft, replace "hex" / "raycast" with handles if you want)

Attach `out/Aere-launch-Vertical.mp4` (or `out/Aere-launch-Landscape.mp4`) to the first post.

---

**1/ (with video)**

i built a keyboard for iphone that's mostly about talking.

it's called aere. you ramble, it writes what you meant. "dinner at 5, nevermind 6" → "dinner at 6". speech runs fully on-device (nvidia parakeet on the neural engine), nothing leaves your phone.

it's also really nice on the iphone duo, folded or split.

free on testflight 👇

**2/**

i've been a little obsessed with numbers, so i built my own test harness: 130 everyday sentences, simulated thumb typos, the exact same taps for every keyboard (ios simulator):
• wrong autocorrects per 100 words: aere 2.9 · hex 6.4 · apple 2.7
• typing error rate: aere 8.8% · hex 13.0% · apple 6.5%
• keystrokes saved by predictions: aere 56% · hex 38% · apple 61%

apple's still ahead on typing. working on it

**3/**

huge credit to hex. it's open source, and it showed you could run parakeet right inside an ios keyboard. aere wouldn't exist without that. and raycast's keyboard proved dictation belongs in the keyboard itself. aere is my take on it: dictation first, typing second.

**4/**

https://testflight.apple.com/join/S5NNvTRe

---

## Notes before posting
- Numbers: our own harness and sentence set, not a public benchmark. Aere was tuned against these same 130 sentences (a stricter untouched set puts Aere at 9.3% typing error; Hex wasn't run on it). 2026-11-24 simulator rerun (iPhone Duo closed, Release builds, held-out 130 sentences x 3 seeds; predictions on bench40). Hex built from source, not the App Store build. Don't claim dictation accuracy or speed vs Hex (same Parakeet model, not compared).
- The benchmark numbers and the bottom-row editor are from the `release-perf-dictation` build. Post once that build is on TestFlight.
- Video footage: real simulator recordings (Parakeet on CPU, Apple cleanup), TTS audio. Style-flip scene is animated.
- Music: built from GarageBand Apple Loops ("Moving On" Bell Lead / Droning Bass / Beat), royalty-free under the GarageBand licence. No credit needed.
