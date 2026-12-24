# "Try it" lessons: onboarding that teaches by doing (2026-11-26)

The owner asked for onboarding like Siri's first-time setup. A card says exactly what to try. You do it for real, in
a text field, with the Aere keyboard up. The app notices that it worked, celebrates for about a second and moves on.

## Where it lives

- **Last step of first-run onboarding** (`OnboardingView.Step.practice`, raw value 6, after Try It).
  - `--onboarding-step 6` opens it.
  - Try It's button now says Continue instead of Done.
  - "Skip All" ends onboarding, like Not Now.
- **Home › Help › Learn Aere** (`Page.learn`, `LearnView`). It lists every lesson, with Done / Needs setup tags.
  "Practice All" runs them all; tapping a row replays one.
- **Home › What's New** (`WhatsNewSection`, under Try It). It offers lessons whose `release` is newer than the one the
  person has seen (`learn.seenRelease` in the app's own defaults).
  - Opening the onboarding lessons marks them seen.
  - Someone updating from a build without lessons sees "7 new things to try" once. "Later" puts it away.
  - When a Tier A feature ships, its lesson (release 2) shows up here.

## The screen (`LessonPracticeView`, Aere/LessonViews.swift)

- **A card** with the title, a "Say" or "Try" tag, the line in handwriting, and a one-line hint.
  - **Show Me** swaps in a short looping ink sketch plus 2–4 steps. The sketches: 🎤 → speech bubble → field; a
    finger holding space and sliding up; a swipe trail through letters; a chip tapped in the bar; a slide left from
    delete.
- **The field** (`lesson.field`), with default text traits, focused on appear so the keyboard is up.
- **A bottom row above the keyboard**: Skip All / Close, progress dots, and Skip → Next → Done.
  - Success auto-advances after 1.4 s. The last lesson waits for Done.
- **Success:** the card washes over, a red tick draws on with eight ink sparks, then "Nice!" and the lesson's line.
  There's a success haptic. Under Reduce Motion it's a still frame.
- **Something isn't set up:**
  - First run leaves the dictation lessons out and says why. That covers no Full Access, or no microphone or speech
    permission.
  - Learn shows the card with the fix instead: Open Settings, Allow, or Turn On Cleanup.
  - The typing lessons (swipe, trackpad) always run; swipe only while the Slide to Type setting is on.
- **Speech model:** nothing depends on Parakeet. Every engine's final text goes through
  `KeyboardViewModel.finishDictation`, and the checks accept both engines' output: digits or words, with or without
  commas (unit-tested). So skipping the download (Apple speech) works the same.

## Lessons (Aere/Lessons.swift)

Each `Lesson` is data:
- id, title, symbol;
- prompt (`.say` / `.action`), hint, Show Me steps and demo;
- setup (a style picker or a Copy button);
- starter text;
- requirements (`.dictation`, `.cleanup`);
- feature (`.shipped`, `.setting(id){…}`, `.pending(id)`);
- release;
- the cheer line;
- the Debug scripted transcript;
- a success check over a `LessonObservation`: the text, the starter text, the keyboard events since the lesson began,
  whether the event channel answered, and the cleanup style.

When the channel didn't answer, the checks fall back to text only, so a broken channel never leaves someone stuck.

### Today's features

| Lesson | What to do | Works when |
|---|---|---|
| Say a sentence | Say "Remind me to call Sam at noon" | `dictation.inserted` and ≥2 words |
| Change your mind | Say "Let's meet at 5, actually 6" | 6/six and no 5/five, after a dictation. The rule pass (`FillerWordCleaner.resolveSelfCorrections`) does this without the model |
| Say the punctuation | Say "Are you free tonight question mark laughing emoji" | "?" and 😂 in the field |
| Undo a cleanup | Say "Um so I think, uh, we're good", tap Undo Cleanup | `cleanup.undone` |
| Pick a style | Pick Casual on the card (it changes the real setting), say "Hey are you coming tonight? I'll bring snacks." | A dictation; with Casual: lower case after the first letter, no "." |
| Slide to type | Slide across h-e-l-l-o | `swipe.typed` (any swiped word) |
| Move the cursor | Starts with "Buy milk / Call Sam / Book flights". Hold space, slide up to the top line, type a word | `trackpad.vertical` and an edit that isn't at the end |

### First run: the highlights only

First run shows only `LessonCatalog.firstRunOrder`:
- dictate, change of mind, voice commands, edit by voice, Fix, slide to delete, slide to type, trackpad.

Lessons whose dictation or Full Access isn't set up are left out, with a note, and so are lessons whose feature is
turned off. Everything else lives in Learn Aere and What's New. That's 20–40 s per lesson.

### Tier A (all merged 2026-11-26 from `integration/tier-a`)

Every Tier A lesson is wired: `.setting("A…") { AppGroupConfig.<flag> }`, so it shows while its setting is on.
`.pending(id)` is still there for future features; Debug `--show-pending-lessons` shows them.

| ID | Lesson | What to do | Done when | Needs |
|---|---|---|---|---|
| A1 | Watch your words appear | Say "I'm on my way, see you in ten minutes": underlined words in the field, replaced at ✓ | `dictation.liveWords` + `dictation.inserted` | dictation |
| A2 | Fix it by voice | Dictate "Buy eggs and milk", ✓; then 🎤 "delete that" on its own (also "delete", "clear", "clear all", "undo", "send", "stop") | `voice.command` | dictation |
| A3 | Edit by voice | Dictate "See you on Saturday at the park", ✓; then 🎤 "change Saturday to Sunday", ✓ (or "add a pizza emoji", or two-thumb select › Edit) | Sunday and no Saturday (+ `voice.edit`) | dictation |
| A4 | Teach it a name | Dictation › Your Words › My Words: add a word with "sounds like", then dictate it | `words.vocabulary` | dictation, Full Access |
| A5 | Fix it once | Fix the same dictated word twice; the third dictation comes out fixed | `words.learnedFix` | dictation, Full Access |
| A6 | Paste your last dictation | ••• › Paste Last Dictation, or the 🕘 Last Dictation chip in an empty field within 2 minutes | `history.pasteLast` | Full Access |
| A7 | Paste what you copied | The card's Copy button copies "Gate B12, 6:40 pm"; tap 📋 Paste | "b12" in the field | Full Access |
| A8 | Fix it | Starter "i has went to the store yesterday"; type a period, tap Fix (the loop chip; see hand-drawn-keyboard-controls.md) | `proofread.applied` | Full Access |
| A9 | Scan text from a photo | ••• › Scan Text, pick a photo | `scan.inserted` | – |
| A10 | Erase whole words | Starter "This sentence has a few extra words"; slide left from delete | ≥2 words gone from the end (+ `delete.swipe`) | – |
| A11 | Times and lists | Say "meet at five thirty" → "Meet at 5:30"; "one milk two eggs" → a list | a dictation + `voice.formatting` (or "5:30") | dictation |
| A12 | Editing panel / one-handed / `:emoji` shortcodes / incognito / open mic | ••• › Edit › Select All; ••• › One-Handed; `:` from the 123 keys, then `fire` › 🔥; ••• › Incognito; double-tap 🎤, talk, say "stop" | `editing.panel`, `layout.oneHanded`, 🔥 in the field, `privacy.incognito`, `voice.openMic` | open mic: dictation |

**Full Access (`LessonRequirement.fullAccess`):** A4–A8. Without it, first run leaves those lessons out, as it does
the dictation ones. Learn shows the card with Open Settings.

### Hex parity (release 3, 2026-11-28, `LessonCatalog.hexParity`)

What's New offers all of them to anyone who saw release 2 (7 lessons, under `whatsNewLimit`). None is a first-run
highlight: `firstRunOrder` is full at 8, and a highlight would cut release 3's What's New down to that one lesson.

| Lesson | What to do | Done when | Needs |
|---|---|---|---|
| Type in two languages | Add Español on Home › Languages, come back, type "I need to comprar pan" | two or more languages on and "comprar pan" in the field | – |
| It reads your text | Starter "We deploy on Vercel."; say "Is Vercel down again" | a dictation + "Vercel" twice, spelled as in the field | dictation |
| Emoji by meaning | Type "celebrate", tap 🎊 | 🎊 (or 🎉 🥳 🪅) in the field | – (shows with Emoji by Meaning on) |
| Never lose a dictation | Talk 10 s, ✕, Undo; the hint and steps also cover the Paste chip and Dictation › Microphone | `dictation.undoCancel` (or `dictation.heldPaste`) then `dictation.inserted` | dictation |
| Dictate anywhere | Home › Dictate Anywhere › Dictate Now, Done, come back, tap "Dictation from Aere · Paste" | `dictation.appPaste` | dictation |
| Color the keys | Pick a colour on the card (the Key Colors swatches, the real setting) | a colour other than the iPhone look picked on the card | – |
| Pull for numbers | Pull e down for 3, a down for @ | `keys.flick` | – (only where flicks are on for this screen: the unfolded Duo by default) |

The lock-screen and app-switch cases of the Paste chip can't be scripted, so they're in the steps, not the check.
"Color the keys" can't show the new keys in place: the keyboard reads the colour when it next appears.

**Wiring in a future feature:**
1. Add its lesson with `feature: .pending("…")` and `release:` one above the newest.
2. When it lands, change it to `.setting("…") { AppGroupConfig.<featureEnabled> }` (or `.shipped`).
3. Correct the prompt, hint, steps and check to the real trigger.
4. Have the feature post its event (below).

Its release number puts it in What's New.

## The keyboard event channel (Shared/KeyboardEvents.swift)

- **What it is:** generic, and it carries no text. A `KeyboardEvent` is a stable string name, such as
  `voice.command`, plus an optional short detail ("delete").
- **Posting:** `KeyboardEventChannel.post(.voiceCommandRan, detail: "delete")`. It's one line, on the main thread.
- **Only while listening.** The app posts `…app.lessons.listening` in these cases:
  - when a lesson opens;
  - every 40 s while it's open;
  - whenever the keyboard appears.

  The keyboard listens for 90 s after the last one (`startListening()` in `viewDidLoad`). `…lessons.stopped` (the
  lesson closed, or the app went to the background) ends it at once. Outside lessons nothing is posted or stored.
- **Two outputs per event:**
  - A Darwin notification `com.sanskarthapa.aere.keyboard.event.<name>`. It has no payload, so it needs no Full Access.
  - With Full Access, the record (name, detail, time) is also appended to `keyboard.events` in the App Group. Only the
    last 20 are kept.
- **Handshake:** the keyboard answers every "listening" with `channel.ready` (a relaunched app's new session may meet a keyboard process still listening for the old one, so "first only" left it unanswered and the lessons fell back to text-only checks).
- **Today's posts** (`// onboarding: lesson event` in `KeyboardViewModel`):
  - `insertDictatedTranscript` → `dictation.inserted`
  - `undoCleanup` → `cleanup.undone`
  - `commitSwipe` → `swipe.typed`
  - trackpad steps → `trackpad.moved` / `trackpad.vertical` (summed per drag, posted in `endTrackpadMode`)
- **Tier A posts** (merged): keys in `KeysFeatures.swift`; bar in `BarTools.swift` and the clipboard chip in
  `KeyboardViewModel`; words in `DictationEditLearning.swift` (My Words, learned fix, the Last Dictation chip) and
  `KeyboardViewModel` (••• › Paste Last Dictation).
- **Privacy:** no text, only while the Aere app shows a lesson, and Darwin names that only Aere listens for. Another
  app could observe them, but they only say "a lesson step happened" while Aere is in front.

## Debug hooks

| Hook | What it does |
|---|---|
| `--onboarding-step 6` | Opens the lessons step |
| `--open-lesson <id>` | Opens the practice cover there (`all` = from the first) |
| `--show-pending-lessons` | Shows the Tier A lessons |
| `--lesson-scripted-dictation` | The app writes each lesson's script to `debug.syntheticTranscript`, the key voice's synthetic speech reads (`SyntheticSpeechBackend`, like `--synthetic-transcript`). 🎤 then "hears" it through the real live path (words in the field, commands at a pause, edit by voice), and ✓ runs the real final text: spoken symbols, cleanup, Undo Cleanup. In a script, "\|" is a pause and "/" starts the next dictation. (Until voice merged, the keyboard had its own hook on the same key; it was removed so voice's tests and the lessons share one path.) |
| `--lesson-no-dictation` | Acts as if Full Access is off |
| `--reset-lessons` | Forgets which lessons were done and seen |
| `--reset-lessons --lessons-seen-release <n>` | As if releases up to n were seen: What's New after an update from n |
| `xcrun simctl spawn <udid> notifyutil -p com.sanskarthapa.aere.keyboard.event.voice.command` | Fakes a keyboard event from the Mac. It counts only once "listening" made the session ready, and with the channel not ready the checks use the text |

## Tests

**Unit tests** (`AereKeyboardTests/LessonTests.swift`):
- the catalog: every Tier A lesson wired, a pending one stays hidden;
- first run is the highlights, minus what needs dictation or Full Access that isn't set up;
- the Full Access lessons, and the words and voice lessons' events;
- What's New;
- progress;
- each check against both engines' output;
- the session (success → auto-advance, skip, Done, unmet requirements);
- the event names and records;
- every scripted dictation through a real `KeyboardViewModel` with the rule-based cleanup.

**UI tests** (`AereKeyboardUITests/LessonPracticeTests.swift`), with the live keyboard:
- swipe, trackpad and slide-to-delete end to end;
- the four cleanup and symbol lessons, plus "Say a sentence", dictated with the scripted dictation;
- the voice-command ("delete that") and edit-by-voice lessons, through voice's live path;
- onboarding → lessons → Skip All → Learn replay;
- What's New;
- no Full Access.

`TEST_RUNNER_AERE_LESSON_SHOTS=<dir>` saves the screenshots.

## Findings and open points

- **What's New and the live keyboard tests.** A What's New card on Home, next to the Try It field, made
  `testFoldAndUnfoldWithTheKeyboardUp` fail on the unfolded Duo. That test measures the platter from pixels and
  refocuses the field after a fold. Launches with `--focus-test-field` (the live keyboard tests) leave What's New out.
  The base commit passes the test, and so does this branch with that rule.
- **More than nine lessons** (Debug, with the pending ones shown) show "5 of 21" instead of dots. The dots pushed the
  buttons off a phone's width.
- **Show Me on the closed Duo** is taller than the space above the keyboard, so the steps scroll under the controls.
  The sketch stays visible.

- **Casual and the first letter.** At the start of a field (or a sentence) the keyboard capitalizes a Casual
  dictation's first letter (`composeDictationInsertion` → `adaptToContext`), so Casual isn't entirely lower case
  there. The lesson tolerates it. Whether that's wanted is the voice agent's or the owner's call.
- **Needs the iPhone:**
  - that the keyboard's Darwin notifications reach the app on a device, with and without Full Access (the setup
    heartbeat relies on the same thing);
  - that the field keeps focus through lesson changes;
  - the real dictation lessons with Parakeet and with Apple's speech.
- **The style lesson changes the real cleanup style** when the person taps one. That's deliberate ("for real"), and
  the success line says it can be changed any time.
