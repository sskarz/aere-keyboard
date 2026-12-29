# Keyboard tools from Tier A: Fix, Writing Tools, Scan Text, Clipboard, My Words, keys features (2026-11-26)

Tier A items A4–A10 and A12 from `docs/research/capabilities/00-master-list.md`. Built by parallel agents on
2026-11-26, merged in `26409ee` (`integration/tier-a`), then polished in `a0dd6ca` and `2ddcf35`. The voice items
(A1–A3, A11, open mic) are in `voice-commands-and-live-text.md`. The lessons that teach all of this are in
`onboarding-lessons.md`. The hand-drawn look of these controls is in `hand-drawn-keyboard-controls.md`.

Every tool here runs on the iPhone. None of it sends text off the device.

## The ••• menu

The ••• button sits at the left of the suggestion bar on every iPhone (it was unfolded-only before). It swaps the keys
for a grid of tiles; the bar stays above. Tapping ••• again, or a panel's ✕, brings the keys back.

- **Tiles:** 1–0 Row, Clipboard, Writing Tools, Scan Text, Paste Last Dictation, Edit (the editing panel),
  One-Handed (not on the unfolded Duo), Incognito. Unfolded, Split and Full appear as well.
- **Adding a tile:** append an entry in `KeyboardViewModel.moreMenuEntries()`. The keys features add theirs through
  `keysMoreMenuEntries()` (`KeysFeatures.swift`).
- **Code:** `AereKeyboard/BarTools.swift` (menu, panels, Fix flow), `KeysPanels.swift` (editing panel, one-handed
  rail).

## A8: Fix and Writing Tools (`WritingTools.swift`, `BarTools.swift`)

**Fix** is a chip that appears at the left of the bar after a sentence that looks wrong. Tapping it rewrites that
sentence with Apple's on-device Foundation Model. Undo puts it back.

How it decides to show:
1. A sentence ends ("." "!" "?"), found by `SentenceFinder.endedSentence`. Each sentence is checked once.
2. After 250 ms (a fast typist's next key cancels it), `ProofreadPrecheck.issueCount` counts likely problems:
   - misspellings from `UITextChecker`, skipping capitalised names and words the keyboard knows;
   - slip words ("alot", "dont", "thier") and slip pairs ("could of", "your welcome");
   - a doubled word ("the the"), except ones English doubles ("that that", "had had");
   - grammar slips with no spelling error, `grammarSlipCount` (added 2026-11-27): subject–verb slips ("i has",
     "they was", "he don't") and wrong past forms after have/has/had ("has went", "have saw"), plus "i seen".
     Pairs never cross punctuation, a helper verb before the subject ("does he have") cancels it, and a lowercase
     "i" alone is never a slip, because the Casual cleanup style is all lower case.
3. iOS 27's `UITextChecker.requestGrammarChecking` is asked too, for up to a second. It returned nothing on the
   simulator and on the device, so Fix never depends on it.
4. The chip shows only if the count is above zero and `proofreadAllowed` holds: the setting is on, Full Access, not
   a password or private field, the field didn't set `grammarCheckingType = .no`, no dictation running, and Apple
   Intelligence available.
5. A space or return typed after the period keeps the chip (`ProofreadOffer.updated(contextBefore:)`). Before
   2026-11-27 that space made it vanish.

Debug builds log why Fix did or didn't show, one line per sentence and no text: `[Fix] offered: 2 issues in a
7-word sentence (precheck 2, grammar checker 0)` or `[Fix] not offered: no Full Access`. Read it in Developer › Log.

The rewrite prompt (`WritingTool.proofread.task`) asks to fix spelling, grammar, punctuation and capitals and keep
the words, order and tone. Since 2026-11-27 it also asks for the simple past when the sentence says when something
happened, so "i has went to the store yesterday" becomes "I went to the store yesterday" instead of "I have gone…".
Fix times out after 8 s.

**Writing Tools** (••• › Writing Tools) works on the selection, or on the sentence before the cursor: Proofread,
Shorten, Friendlier, Professional, Emojify. The result shows in the panel first; "Use this" replaces the text, with
Undo in the bar.
12 s time-out.

**Tests:** `AereKeyboardTests/BarToolsTests.swift`, `ProofreadGrammarTests.swift` (the grammar rules and their
false positives), `AereKeyboardUITests/LessonPracticeTests.testFixItLessonEndToEnd` (types the lesson sentence on the
live keyboard, waits for the chip, taps it, checks the result).

## A9: Scan Text (`PhotoTextScan.swift`)

••• › Scan Text opens the system photo picker inside the keyboard. It runs out of process, so the keyboard needs no
Photos permission and sees only the photo picked. VisionKit's `ImageAnalyzer` reads the lines (also out of process:
+1.4 MB in the keyboard, where in-process Vision OCR cost +142 MB). The photo is shrunk with ImageIO first, so a 48 MP
photo is never decoded at full size. Tap lines to tick them (red outline and scribble), then Insert, or Insert All.
Nothing is kept.

UI test: `BarToolsUITests.testLiveScanTextOpensThePickerAndReadsAPhoto`. It skips when the simulator's photo library
is empty; add a photo with text first (`xcrun simctl addmedia <udid> <png>`). It saves `scan-results` and
`scan-selected` screenshots with `TEST_RUNNER_AERE_KEYBOARD_SHOTS=<folder>`.

## A7: Clipboard (`ClipboardHistory.swift`, `SmartChips.swift`, `ClipboardCapture.swift`, `Shared/ClipboardHistoryStore.swift`)

- **Chips for a fresh copy:** "📋 Paste" for the whole copy, plus a chip for a phone number, email, link or address
  inside it. The keyboard checks every 2 s what kind of thing is on the clipboard with
  `UIPasteboard.detectPatterns`, which doesn't read it and shows no paste banner. It reads the text only when a chip
  is tapped (or for Save What You Copy, below). iOS may then ask "Allow Paste".
- **Clipboard panel** (••• › Clipboard): text copied with Aere's own Copy or Cut, what the two features below saved, and
  clips the user pinned. Unpinned clips last an hour. Aere's own Copy and Cut keep nothing in password, code and card
  fields. Turning it off in Smart Suggestions deletes it all.
- **Save What You Copy** (added 2026-12-29, a user's request; off by default, and asks before it turns on): while the
  keyboard is up it reads each new copy and keeps its text. `ClipboardCapture.decide` has the rules in order:
  - One look at `changeCount` serves the chip and the capture (every 2 s, `textDidChange`, a cursor move), and works with
    the chip off. Nothing is read in the keyboard's first 0.5 s, while dictating, or with under 20 MB of memory left.
  - Each copy is handled once, also across keyboard processes (`clipboardCaptureHandledChange`), and is marked before
    the read: a deleted clip doesn't come back, and a copy that ends the keyboard isn't tried again at every opening.
    `changeCount` starts again when the iPhone restarts: at a lower count, the copy there now is let go, unread.
  - Password, code and card fields and Incognito: not read, and never saved later from another field. A copy saved in the
    field before (a sign-in page's email field) is taken out again unless it is pinned or was saved on
    purpose too. A field iOS hasn't described (`isBlank`): not read, decided again at the next look; pasted there through
    Aere, it is never saved.
  - **Most password fields show Apple's keyboard, so Aere never sees them.** A password still on the clipboard at the next
    opening is read, and kept if it doesn't look like one. Never write that passwords are never saved.
  - After the read everything is checked again, the settings too. The keyboard having gone away is fine; the text field
    isn't touched. A password field or Incognito during the read, or a paste through Aere in a field iOS hasn't described,
    cancels it: the answer isn't saved. A read iOS doesn't answer holds up others for 60 s or until the
    keyboard next appears.
  - `ClipboardSafety.looksSecret` drops codes, card and social security numbers, generated passwords and keys, "password:
    …", backup codes and recovery phrases, also inside a longer text. In doubt it drops. It can't know a password that
    looks like a word.
  - The text is read as a file (`SystemClipboardReader`), so at most 16 KB of it is ever loaded. What iOS itself holds in
    this process while it hands over a big copy isn't documented: `testMemoryOfReadingBigCopies` measures it. iOS's file
    is deleted right after the read. If iOS ended the keyboard meanwhile it stays, and an opening at least 5 minutes later
    deletes it (`deleteLeftovers`).
  - In the first milliseconds after a copy its count is new, but `hasStrings` may be false and the text can't be loaded.
    So a new copy is looked at twice, 0.3 s apart (`settleTime`), and only the second look reads it or lets it go.
  - Not known yet, needs an iPhone: whether `changeCount` or `detectPatterns` on the main thread waits while iOS asks
    "Allow Paste" for the read (then the looks must pause meanwhile), what a refusal looks like, whether a copied link
    offers plain text, and what a tap on the Paste chip does during a read.
- **Save Clipboard to Aere** (`Aere/SaveClipboardIntent.swift`, `ClipboardSaver.swift`): an App Intent for the Action
  Button, Back Tap, Siri and Shortcuts. With text from Get Clipboard it runs in the background; without, Aere comes to
  the front, since only an app in front may read the clipboard. A deliberate save: also in Incognito, whatever it looks
  like.
- **The clips' files:** pinned clips in `clipboard-history.json`; unpinned ones (30 at most) in
  `clipboard-history-recent/`, left out of backups. The app and the keyboard both write them, so every change re-reads
  them first, on one background queue (`ClipFiles`), without a file lock (0xdead10cc). A file that can't be read (locked
  phone) is never written over. Expired clips go when the keyboard or the app opens, all clips when Clipboard is off.
- **What iOS shows of a secret copy** (Xcode 27.3 SDK, and the strings of `pasted` in the 27.3 simulator runtime): iOS
  27.3 added `UIPasteboard.OptionsKey.concealed`, a write-only option. `UIPasteboard.h` has no property to read it, and
  `pasted` checks `com.apple.Pasteboard.read-concealment`, Apple's own entitlement, before it tells. So a keyboard can't
  see that mark; only the nspasteboard.org types some password managers add show up in `types`. Reading without "Allow
  Paste" needs `com.apple.Pasteboard.paste-unchecked`, also Apple's own.
- **Simulator caveat:** the simulator can't show "Allow Paste", so a keyboard's read of another app's copy is refused
  until Settings › Apps › Aere › Paste from Other Apps is set to Allow
  (`BarToolsUITests.testZZAllowPasteFromOtherAppsHelper`). The test
  `testLiveFreshCopyChipPastesJustThePhoneNumber` is timing-sensitive and failed once on 2026-11-27, then passed on a
  rerun.

## A4–A6: My Words, learned fixes, Last Dictation, history (`DictationVocabulary.swift`, `DictationEditLearning.swift`, `Shared/DictationWords.swift`)

- **My Words (A4):** words and names with "sounds like" spellings, and "when I say this, write that" replacements.
  They are recognition hints for SpeechAnalyzer, the spelling every engine's final text keeps (Parakeet takes no
  hints, so this matters most there), and known words for autocorrect. Edited in the app: Dictation › Your Words.
- **Learned fixes (A5):** the keyboard watches what happens to a dictation after it lands. A word changed the same way
  twice and never contradicted becomes a fix applied to later dictations. Only the changed words are kept (at most
  three a side), never the dictation. See or delete them in Dictation › What Aere Learned.
- **Last Dictation (A6):** for 2 minutes after a dictation, an empty field offers a 🕘 Last Dictation chip. If a
  dictation didn't reach the field (checked 0.6 s after inserting), the chip is offered at once.
- **Dictation History:** the last 20 dictations for 7 days. On unless turned off in Dictation › Dictation History,
  which deletes it. Never kept from password, code or card fields.
- Much of this is ported from Hex (MIT, commit `bfa2520`); see `THIRD_PARTY_NOTICES.md`.

## A10, A12: keys features (`KeysFeatures.swift`, `KeysPanels.swift`, `Shared/KeysSettings.swift`)

- **Delete swipe (A10):** hold delete and slide left to mark whole words, with a preview in the bar; lift deletes, and
  a Restore chip brings them back. After Hex's `DeleteWordSwipe` (MIT).
- **Editing panel (A12):** arrows, word and line jumps, Select, Copy, Cut, Paste, Select All, Clear All. Repeating
  keys use a main-run-loop `Timer`, so they keep repeating while the extension's frame clock stalls.
- **One-handed:** the keys narrow towards one side (iPhone and the closed Duo; the unfolded Duo can split the keyboard instead).
- **Symbols on letters** (a → @ …) and **":emoji" shortcodes** in the bar (token rules after Hex's `EmojiShortcode`).
- **Incognito:** a manual switch (`AppGroupConfig.isIncognitoActive`). Every feature that learns or stores reads it.
- **Tests:** `KeysFeaturesTests.swift`, `KeysUITests.swift`.

## Developer menu: Debug only

App Store guideline 2.5.19 (Oct 2026) forbids hidden or dormant features, so the Developer menu and its touch trace
exist only in Debug builds. The gate is `AppGroupConfig.developerToolsCompiledIn`. A Release build also deletes any
touch trace or unlock flag an older build saved (`removeDeveloperToolsDataIfCompiledOut`, called at launch).
Debug builds unlock it by long-pressing Version in About.

## Open questions

- **Apple PCC tier** (C1 in the master list): needs a managed entitlement for the app and keyboard App IDs, which the
  owner must apply for. Not started.
- **Phone checks still to run** (`phone-session-2026-11-26.md`): Fix and "make it shorter" latency with the real
  model, whether iOS asks "Allow Paste" every time or once, Scan Text speed, Parakeet memory under iOS 27.
