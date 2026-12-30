# Aere App Store screenshots: plan

Ten screenshots in one story, the same order on every device. Each one is a page from Aere's notebook: warm
paper with the dot grid, a bold italic serif headline with a short red marker stroke under its key words, one
plain sub-line, and a real capture of the app inside a phone drawn in ink (hand-drawn outline, checker shadow).
Red only does what a red pen does: underline, circle, cross out, point. Handwriting (Noteworthy) is only for what
you *say* and for margin notes. No gradients, no photoreal device frames, no claims, no prices.

## Order

The first three show in search results, so they carry the whole pitch: **it's a dictation keyboard in every app,
it cleans up what you say, and you can fix it by voice.**

| # | Headline | Sub-line | The phone shows | Why here |
|---|---|---|---|---|
| 1 | **Dictate in any app.** | Talk, and your words appear right in the keyboard. Written on your iPhone, not a server. | Messages, mid-dictation: live underlined words in the field, the ink scribble bar with its handwritten caption. A close-up card of the bar; a red loop on the real one. | The hero. What it is (a keyboard), what it does (dictation), where (anywhere), and that it's private, in one look. The ink bar is the signature visual. |
| 2 | **Say it messy. Send it clean.** | The ums and the changes of mind come out. Only what you meant goes in. | Field: "Let's meet at 6." with the Undo Cleanup chip circled. A note card: *you say* "um, let's meet at 5, actually 6" with "um" and "5, actually" scribbled out in red. | The website's own line and Aere's biggest difference from Apple dictation. |
| 3 | **Edit with your voice.** | Say "change Saturday to Sunday", and it's done. Or "delete that", "undo", "send". | Field: "See you on Sunday at the park." with "Edited · Undo". A close-up of the bar hearing "Change Saturday to Sunday". | The second differentiator: you never have to touch the text. Rounds out the top three. |
| 4 | **Punctuation, out loud.** | Say "question mark", "new line" or "laughing emoji". Times like "five thirty" come out as 5:30. | Field: "Are you free tonight? 😂". A note card with "question mark" and "laughing emoji" circled. | A quick, visual win people try in the first minute. |
| 5 | **Fix it in one tap.** | Aere spots a slip and offers Fix. Apple Intelligence rewrites it on your iPhone, with Undo. | The "Fix it" lesson: "i has went to the store yesterday." with the Fix chip (the loop mark) circled, and a card with the result "I went to the store yesterday." | Typing help, not just dictation; shows the Fix loop mark (never ✨). |
| 6 | **Never lose a dictation.** | Tapped ✕ by mistake? Undo. Phone locked mid-sentence? Your words wait to be pasted. | "Discarded 0:13 · Undo" in the bar, close up. | Trust: the fear with any dictation tool is losing a long ramble. |
| 7 | **Dictate from anywhere.** | Action button, Control Center, Lock Screen or Siri. Your words wait in the keyboard, ready to paste. | The keyboard's "Dictation from Aere · Paste" chip, under the Dictate Anywhere setup list (Action Button, Control Center, Lock Screen). | Reach beyond the keyboard. Later because it's a power feature. |
| 8 | **Six languages. Mix two.** | English, Español, Français, Deutsch, Português, and Telugu in English letters. Type two at once. (Telugu is typing only, so no word about dictation here.) | A Spanish dictation, "Nos vemos a las seis en el parque.", under the Languages page (Español + English, Bilingual Typing on). | Opens the audience; most people only need to see that their language is there. |
| 9 | **Keys, drawn by hand.** | Paper, Ink, Red, Blue or Green keys with ink edges. Or keep the iPhone look. (Duo, unfolded: full size or split, pull a key down for its number.) | **Dark mode** capture with Red keys; small cards of the Ink, Paper, Blue and Green keyboards. Duo: split keyboards in Ink and Paper. | The look. It's the one dark-mode screenshot (owner's call: one dark capture, on a looks slide, not in slots 1–3). Labels on the dark screen are in chalk, the app's dark-mode ink. |
| 10 | **Your voice stays on your iPhone.** | Speech turns into text right on the device. No account, no analytics, no ads. (Not "nothing leaves": with your own key, dictated text goes to the company you chose.) | The app's Allow Dictation page, the website's drawing (a phone circled in red, the cloud crossed out, "stays here") and the Aere mark. | Closes on the promise, and ends with the brand. |

## Devices and sizes

| Folder | Size | App Store Connect slot |
|---|---|---|
| `iphone-6.9/` | 1320 × 2868 portrait | iPhone with Dynamic Island, large display |
| `iphone-6.3/` | 1206 × 2622 portrait | iPhone with Dynamic Island, medium display (the required one) |
| `iphone-duo/` | 5 at 1398 × 2034 portrait + 5 at 2853 × 2007 landscape, one upload | iPhone Duo |

The iPhone sets use the order above. Every PNG is opaque (no alpha), 8-bit RGB and tagged sRGB
(`src/tools/flatten.swift`).

## iPhone Duo: 5 closed + 5 unfolded, one upload

The Duo slot accepts both of the Duo's displays: the closed **outer** display, 1398 × 2034 portrait, and the
**unfolded inner** display, 2853 × 2007 landscape (these are the sizes the Duo simulator captures in each posture).
Following Apple's own Duo listings, which are mostly unfolded with some closed, the set is 5 + 5. The ten slides are
the same ten stories as the iPhone set:

- **Unfolded** takes the slides that need the big screen: the full-size keyboard, the split keyboard and Key
  Flicks, and the wide layouts.
- **Closed** takes the phone-like ones, each on a real closed-Duo capture.

The order interleaves the two kinds and puts the strongest of each first. The first three (shown in search) are the
hero, the cleanup and edit by voice.

| # | File | Display | Story |
|---|---|---|---|
| 1 | `01-dictate-in-any-app.png` | unfolded | the hero: live dictation over the full-size keyboard |
| 2 | `02-say-it-messy.png` | closed | messy → clean, Undo Cleanup |
| 3 | `03-edit-with-your-voice.png` | unfolded | "change Saturday to Sunday" |
| 4 | `04-fix-it-in-one-tap.png` | closed | the Fix lesson, before and after |
| 5 | `05-keys-drawn-by-hand.png` | unfolded | Key Colors in dark mode, split keyboards, Key Flicks |
| 6 | `06-punctuation-out-loud.png` | closed | "question mark", "laughing emoji" |
| 7 | `07-six-languages.png` | unfolded | Spanish dictation, the Languages page |
| 8 | `08-never-lose-a-dictation.png` | closed | "Discarded 0:13 · Undo" |
| 9 | `09-dictate-from-anywhere.png` | unfolded | the Dictate Anywhere cards (no device) |
| 10 | `10-your-voice-stays-on-your-iphone.png` | closed | the Allow Dictation page and the "stays here" drawing |

Each Duo shape has its own composition, not the iPhone's stretched:

- **Closed:** the words on top, then the closed Duo drawn in ink, a wide phone whose fold is a second line on the
  left edge. The notes sit over the conversation's empty space.
- **Unfolded:** the headline on one line, a big unfolded Duo underneath, and the notes in the wide margins.

Every closed slide uses closed-Duo captures (`src/captures/duo-closed/`). The unfolded slides use unfolded captures
(`src/captures/duo/`) wherever the keyboard shows. Some cards are iPhone crops of app screens or of a result field:

- slide 3: the edited result field, "See you on Sunday at the park." with Edited · Undo;
- slide 7: the Dictate Anywhere screens. The Dictate Anywhere UI test fails on the unfolded Duo, so those screens
  were captured on the iPhone; the app's UI is the same;
- slide 8: the Languages page.

The pages for stories 2, 4, 5, 6 and 10 still have an unfolded layout too. It isn't rendered for the slot, but it's
kept in case the owner ever wants an all-unfolded set (change `DUO` in `src/render.cjs`).

## Sources and re-rendering

Everything is editable HTML: one file per screenshot in `src/shots/` (headline and sub-line in the `<header>`,
layout for portrait and landscape in the `Aere.shot({...})` call below it), shared style in `src/lib/aere.css`, the
pen (seeded, so lines wobble the same every time, ported from `website/site.js`) and layout in `src/lib/aere.js`.

Re-render every size and the contact sheet with one command (needs Google Chrome; fonts come from the Mac):

```sh
cd marketing/app-store-screenshots/src && npm install && npm run render
```

`node render.cjs 03` renders one shot; `node render.cjs --only iphone-duo` one size.

## Captures (`src/captures/`)

All real, from this repo's Debug build on simulators made for this (an iPhone 18 Pro Max and an iPhone Duo,
iOS 27.3; the Duo was captured unfolded and closed; all deleted afterwards), with the status bar at 9:41, full battery and full bars. Apple's speech models
don't run in the simulator, so dictations used the app's Debug synthetic speech (`--synthetic-transcript`, the
keyboard's real live path, cleanup and formatting; the text in the field is what Aere produced). Taps came from the
UI tests' script helpers (`KeyboardEndToEndTests/testZZKeyboardScriptHelper`, `DuoSplitViewTests/testZZDuoScript`),
plus `LessonPracticeTests/testFixItLessonEndToEnd` and `OutsideDictationUITests/testDictateNowCopiesThePolishedText`
for their screens. No Developer menu is visible anywhere. Key colours were set through the App Group setting and
put back to the iPhone look afterwards; the dark capture used `xcrun simctl ui <udid> appearance dark`.
