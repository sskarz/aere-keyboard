# Voice: live words in the field, voice commands, edit by voice, spoken formatting, open mic (2026-11-26)

Tier A items A1, A2, A3 and A11 and open mic from `docs/research/capabilities/00-master-list.md`. Code:
`AereKeyboard/VoiceDictation.swift` (A1, A2, A3, open mic), `AereKeyboard/SpokenFormatting.swift` (A11),
`Shared/VoiceSettings.swift` (settings), `Aere/VoiceSettingsSection.swift` (Settings › Dictation). Tests:
`AereKeyboardTests/VoiceDictationTests.swift` (43), `AereKeyboardUITests/VoiceDictationUITests.swift` (5). Typing while
dictating: `AereKeyboard/DictationTyping.swift`, `AereKeyboardTests/DictationTypingTests.swift`.

## Where it sits in the pipeline

`KeyboardViewModel.finishDictation` → `SpokenSymbols` → **`voiceRouteFinalText`**:
1. Commands (A2) run, or are dropped from the text.
2. An instruction (A3) is applied to the selection or the last dictation instead of being typed.
3. Numbers, lists and emails (A11) are formatted.

Then the cleanup runs (Apple Intelligence or the rules). The cleanup's answer is formatted again; the formatting is
idempotent. While recording, the live caption also goes to the field (A1) and to the command spotter.

## A1 Live words in the field

- Each caption change becomes `setMarkedText(caption, selectedRange: end)`. It is spaced and cased for where it lands,
  and numbers and emails are formatted. At the end, one `insertText(final)` over the marked words puts in the final
  Parakeet + cleanup text. Undo Cleanup still works. (Until 2026-12-26 it was `setMarkedText(final)` + `unmarkText()`: a
  return right after it, "send", reached the app before the text. See "What an app gets" below.)
- **Measured in the iOS 27.3 simulator** (a UIKit text view, the `--notes-test` page):
  - `documentContextBeforeInput` **leaves marked text out**: it stays the text from before the dictation. So the host
    check accepts "start context" or "start context + marked words". It gives up (bar caption only, for that field,
    for the rest of the keyboard session) when the context is anything else twice in a row, e.g. the cursor moved.
  - **Taking marked words out loses the next `deleteBackward`.** Tried: `setMarkedText("")` + `unmarkText()`, then
    `insertText("")`, then commit + delete. Each time "delete that" right after left one character (or ate too many).
    The cause is the order below: the delete reaches the app before the empty marked text does, and takes the marked words.
  - So a command ("Delete that", "Send", …) and a possible instruction ("Change …" right after a dictation) are
    **never shown** as marked words. Only real words are, and those end by being committed, never removed. Exception:
    "Hello. Delete that." in one dictation leaves nothing; the marked "Hello." is cleared at the end. Nothing else is
    deleted right after, so it is safe.
  - **An instruction is judged without the commands after it** (`VoiceEditInstruction.mayBeInstruction`), the way the
    final text is. Fixed 2026-11-30: in open mic, "change Saturday to Sunday" [pause] "stop" became two sentences at
    "Stop", stopped looking like an instruction and was marked; at the end the marked words were taken out and the
    edit's first delete was lost, giving "Saunday". It happened on every iPhone, not only the Duo; ✓ was fine because
    the caption stayed one sentence. A caption that already parses as an instruction (the engine's period inside it,
    "Change Saturday. To Sunday") isn't marked either. Tests: `OpenMicTests.testOpenMicChangeXToYThenStopEditsExactly`
    (the fake host loses the delete like UIKit does) and `VoiceDictationUITests.testOpenMicEditByVoiceThenStop`.
- When the keyboard goes away mid-dictation, the words stay in the field as typed text, with no "Paste Dictation".
  When the field changes (`documentIdentifier`), the dictation ends.
- Not in password, code or card fields (no dictation there). Not over a host selection, which an edit may want.
- Setting: Settings › Dictation › While You Speak › **Show Words in the Text Box** (on).

## Typing while dictating (2026-12-26)

**The bug (1.0.1):** the live words are marked text, and in every app the next `insertText` or `deleteBackward` replaces
marked text. The key handlers never looked at the dictation, so the first key typed while dictating erased the words, and at
the end the whole recording's text went in on top. After a tap elsewhere in the text, the app had committed the words and
the next caption was marked a second time at the new place.

**Now** the first edit by hand ends the words said so far as a *piece*, before the edit reaches the app
(`voiceHandEditBegins`):
1. The marked words are committed by inserting them over themselves (`voiceInsertOverMarkedWords`), never by `unmarkText`,
   which doesn't hold when another edit follows in the same turn. For a delete, the words go in without their last
   character. A return follows one turn later (`sendReturnNextTurn`), except in web fields. The shadow, the trail and the
   undo ledger learn the text; autocorrect forgets the word before the cursor, so it never changes dictated words.
2. `WebViewDictationEngine.splitDictation` ends that recognizer while the microphone and the bar stay as they are.
   `FollowOnSpeechBackend` keeps the audio until the old recognizer has finished, then makes the next one and hands it
   over. Recognizers never overlap, and nothing said is lost.
3. The piece's final text (Parakeet, formatting, My Words, the cleanup) replaces exactly its own words
   (`voiceReplaceBehindCursor`: back, delete, insert, forward, in one turn of the main loop), and only the characters that
   differ. `DictationTrail` knows what was typed after the piece. If the app's text doesn't end with the piece and that
   typing (cursor moved, message sent, another field, a delete into the words), the live words stay. The app itself must show
   everything that changes and all that follows: a message sent on return leaves an empty field, which looks like the old
   text cut short at the line break.
4. The next words show again once typing has paused for 1 s and no piece still waits for its final text. Until then only
   the bar shows them.

### What an app gets (measured 2026-12-26)

iPhone 17 Pro simulator, iOS 27.3, a temporary probe in the keyboard. Fields: `UITextView`, SwiftUI `TextField` (one line, and
several), a web `textarea` and a `contenteditable` in a `WKWebView`. The field holds "Plan:" with " meet me" marked. Everything
in a row happens in one turn of the main loop unless it says later. The same in all five fields unless noted.

| The keyboard's calls | The field afterwards |
|---|---|
| `unmarkText`, insert "q" (the first version of the fix) | "Plan:q": the words are gone |
| insert the words, insert "q" | "Plan: meet meq" |
| insert the words and "q" in one call | "Plan: meet meq" |
| `unmarkText`, one turn later insert "q" | "Plan: meet meq" |
| `setMarkedText`, `unmarkText`, insert "q" | "Plan:q meet me" |
| a new `setMarkedText`, insert the words, insert "q" | "Plan: meet meq meet me": the words twice |
| a new `setMarkedText`, `setMarkedText("")`, `unmarkText`, insert the words, insert "q" | "Plan: meet meq" |
| insert the words, delete; later delete | "Plan: meet m", then "Plan: meet " |
| `unmarkText`, move 3 back; later insert "q" | "Plan: meetq me"; the web fields: "Plan: meet meq" |
| insert the words, move 3 back; later insert "q" | "Plan: meetq me" |
| `unmarkText`, insert a return | words gone; one-line field: they stay marked and there is no return |
| insert the words, insert a return | both there, but as one change " meet me\n", which no app sends on |
| insert the words, one turn later a return | two changes |
| `setMarkedText("")`, `unmarkText`, delete, delete | the words go and one character: a delete is lost |
| insert "x", delete, then more deletes or text | right; the app is told of the "x" and then of the rest |
| `setMarkedText(final)`, `unmarkText`, insert a return | "Plan:\n Met me."; one-line field: the final text never comes |
| later, behind a typed "q": move back, delete the words, insert the final text, move forward, mark the next words | right |
| any edit once the field has lost its focus | nothing arrives; in the three app fields the words stay marked |
| coming back to it, insert "q" | app fields: "Plan:q", the words are gone |
| coming back to it, `unmarkText`, later insert "q" | "Plan: meet meq" |
| `unmarkText` with nothing marked, before, between and after other edits, also with the cursor in the middle | nothing changes |

- **A turn's inserts, deletes and moves reach the app first, together, and marked text after them.** The next turn is a
  `DispatchQueue.main.async` from the call; a block that was queued already is still the same turn.
- **`documentContextBeforeInput` doesn't show it.** Right after the calls it is the text as the keyboard means it
  ("Plan: meet meq" while the field holds "Plan:q"), so only the field itself tells. `VoiceTestHost` in the tests works the
  same way: 40 tests fail on the `unmarkText` version.
- So a caption in the same turn as a key is taken back before the words go in (`markIsOnItsWay`), and words left marked in a
  field the keyboard went away from are unmarked when it comes back (`VoiceLeftWords`).
- So words are taken out before a voice command or an edit by voice with a letter over them and its delete
  (`voiceClearLiveText(editsFollow:)`), and "send" after any edit of the same turn waits a turn (`editedThisTurn`). Not
  covered: "Hi. Send. How are you? Send." in one dictation, where the text after the first send would have to wait for it.
- After a return, a final text waits 0.3 s (`mayBeSending`): it came with the return once, the context still showed the sent
  words, and its period went into the next message.
- "Clear all" goes on in the background while iOS shows more of a long text. New text ends that, "send" right after it does
  nothing, and "send" after new text asks for a tap, because old text may still be there.
- In a web field the words and a return are still one change: a page that sends on the Enter key gets a new line instead. A
  return on its own would overtake the words there (`mayBeWebField`).

Details:
- Every way to edit calls the hook before it reads the text: keys, space, return, delete, suggestions, swiped words, the
  trackpad, the editing panel, emoji, paste and the bar's tools. `proxyInsert`, `proxyDeleteBackward` and
  `proxyAdjustPosition` call it too, as a net. The dictation's own edits run in `voiceOwnEdits`.
- **A caption is always a little behind the speech.** When a piece keeps its live words, the words its recognizer heard
  after them (`DictationTrail.wordsAfter`) are late words. While their dictation is listening they go on with its next words,
  unless Return was typed after them and the app no longer shows the piece (`voiceWasSent`): then they are kept, too.
  Everything else goes through one check (`voiceLateStep`): into the field only when the same field still shows the end of
  the piece and all that was typed after it before the cursor, and nobody has typed for 1 s, holds delete or the trackpad,
  or has selected text. After a message was sent, after a tap elsewhere, in an app that shows no text, or after 5 s of
  waiting, they are kept for Paste Dictation instead, never written on a guess. What was said in Incognito or a private
  field is never kept, also when that has changed since. ✕ doesn't drop late words from before the last edit; while it offers
  Undo they wait for that. An error does the same. They never replace another dictation that is held: then they go to
  Dictation History, if that is on. When the keyboard goes away, only those last words are held. Words carried over (`carried`) travel in front of
  whatever is held, checkpointed or put back by Undo (`HeldDictation.leadingText`).
- An end mark the live words didn't show is dropped when typing cut the sentence short ("Meet me at" + " Vercel"), unless a
  line break was typed next.
- Voice commands in a piece ended by typing never act on the field, except "stop", which ends the dictation.
- Nothing said yet: only the place of the first words is read again.
- Words only the bar shows (live words off) go in as text before the typing, with a space before a letter or digit. A return
  takes them along even without a pause, and follows a turn later, so apps that send on return see it on its own. A word
  typed right before them isn't autocorrected then.
- Typing after ✓ (transcribing, cleaning up) commits the words the same way, and the final text takes their place. No Undo
  Cleanup is offered then.
- ✕ drops what was said since the last edit; what is in the field stays, and earlier pieces still get their final text.
  An empty rest ends quietly.
- A tap in the app's text: `selectionDidChange` / `textDidChange` look at the text around the cursor (twice, 50 ms apart,
  and only in an app that has shown the words where they belong). If the cursor left the words, they stay as they are and
  the dictation goes on at the cursor.
- An app that leaves marked words out and suddenly shows them has committed them where they are, but only when it left them
  out for over 1.5 s (`HostTextShadow.maxLagSeconds`) and shows the newest ones: else it is a slow app catching up.
- An app that respells the marked words (curly apostrophes, its own substitutions) hasn't moved its cursor, as long as the text
  after the cursor is the same and the words don't just stop early (a tap inside them); one that shows no
  text at all keeps its live words, and the next ones are spaced from what the keyboard knows it sent.
- One history entry per piece; nothing is learned from typing between dictated words.
- **`adjustTextPosition` must never run while words are marked.** Anything that nudges the cursor on its own has to check
  that the state isn't `.recording`, `voiceWordsAreMarked` is false and `voice.typing.ownEdits` is 0 (a final text on its way
  in moves the cursor back and forth). `canAskForFieldSettings` does. It calls the app directly, not `proxyAdjustPosition`,
  so asking is no edit by hand and a waiting piece keeps its place.
- A swiped word's other readings replace the swiped word only while it stands right before the cursor and after the dictated
  words. A swiped name after dictated words is left alone like any other.

## A2 Voice commands

| Say | Does |
|---|---|
| "delete that" / "delete this" / "scratch that" | removes the last dictation (or the host's selection) |
| "delete" / "delete last word" | removes the last word |
| "clear" | removes the last sentence |
| "clear all" / "delete everything" | empties the field. It goes on while the host shows more text, up to 2 s |
| "undo" | reverses the last thing Aere did |
| "stop" | ends dictation, open mic included |
| "send" | a return, only where the return key is Send. Elsewhere the bar says "Tap Send to send." |
| "new line" / "new paragraph" | (`SpokenSymbols`, as before) |

- **A command counts only on its own:**
  - either as a whole sentence of the final text (the engine's period standing for the pause, the same rule as
    `SpokenSymbols`),
  - or when the live spotter (`LiveCommandSpotter`) hears it with ≥ 1 s of unchanged caption before and after.
  - The spotter ends the dictation by itself, so "…see you soon [pause] send [pause]" sends with no ✓.
  - "I'll send it tomorrow", "delete the photo" and "clear skies" are words.
- **Inside one dictation:** "Hello there. Delete that. Hi Sam." inserts only "Hi Sam.", and "Hi. Send. How are you?"
  sends twice.
- **Exact undo:** `VoiceEditLedger` records what Aere took out and put in at the end of the field. Undo only runs while
  the field still ends the way Aere left it, so it never eats what the user typed since. It lives in memory and is
  reset for each field. The bar says "Deleted “…” · Undo", "Cleared last sentence · Undo", "Cleared all · Undo",
  "Sent", "Nothing to undo".
- Setting: Settings › Dictation › Voice Commands › **Voice Commands** (on).

## A3 Edit by voice

- **Triggers** (explicit ones first, so a dictated sentence is rarely rewritten):
  1. The new **Edit** action on a two-thumb selection: the next thing said is the instruction (bar: "Say how to change
     it").
  2. A dictation that is *only* an instruction, said right after a dictation (the last dictation still ends the field)
     or with text selected in the host. Accepted patterns:
     - "change / replace / swap X to / with Y"
     - "add a … emoji"
     - "make it / this / that …", "rewrite / rephrase / shorten it", "turn it into …", "translate it …", "fix the
       spelling / grammar", "say it more …"
- **No model needed:** "change X to Y" (the last whole-word match, keeping its capital) and "add a pizza emoji". If X
  isn't in the text, it's a dictated sentence after all ("Change the oil to synthetic.").
- **Anything else** goes to Foundation Models on device. The instruction plus the text run under greedy settings and
  permissive guardrails, with a 10 s cap. The bar shows "Editing…"; the answer is checked (not empty, not a refusal,
  a sane length) before it replaces the text.
- **Undo** is in the bar ("Edited · Undo") and spoken ("undo").
- **Never learned as a fix:** an edit by voice stops "Learn from my fixes" following that dictation (fixed 2026-11-30;
  before, two "change Saturday to Sunday" edits taught `saturday → Sunday`, applied to every later dictation).
- **Without Apple Intelligence:**
  - In the Edit mode, the bar says "Editing needs Apple Intelligence. “Change X to Y” still works."
  - An instruction said without the Edit mode is typed as said.
- Setting: Settings › Dictation › Voice Commands › **Edit by Voice** (on). It also shows the Edit action.

## A11 Spoken formatting (ported from Hex, MIT)

- **Numbers as digits:** Hex's `SpokenNumbers` verbatim, apart from the language check. Aere adds one thing: a clock
  time after "at / by / until / around / before / after / since / from" needs no am / pm ("meet at five thirty" →
  5:30). Hex left that as said.
- **Lists:** Hex's `SpokenLists` (English) without its line breaks and "dash" bullets, which `SpokenSymbols` handles.
  Aere adds a list said without commas, "one milk two eggs" → "1. Milk / 2. Eggs":
  - every item is 1–3 words;
  - the first marker starts a clause (or follows "list" / "items");
  - "one of them", "one more", "one day" stay prose.
- **Emails:** Hex's "at the rate" / "at sign", plus a plain "at" when:
  - the domain is a mail provider (gmail, outlook, icloud, …), or
  - the sentence mentions an email ("my email is sam at acme dot com").

  "I work at google dot com" and "meet me at the office" stay.
- **Tests:** Hex's guard sentences are tests (44 written as digits, 64 left as said, 50 prose sentences that are no
  list). Two of Hex's guards changed on purpose: "at three thirty" and "at seven fifteen" are now times.
- **Where it runs:**
  - before the cleanup, and on its answer;
  - on the live words, except lists;
  - without Apple Intelligence too.
- Setting: Settings › Dictation › While You Speak › **Write Numbers, Lists and Emails** (on).

## Open mic

- **Turn it on** by double-tapping the mic: a second tap within 0.45 s of the start, on the bar mic or the bottom-row
  mic key.
- **While it's on:**
  - there's no silence stop;
  - the bar says "Open mic · say “stop” to end" until words arrive;
  - after a command at a pause, it inserts or acts, then listens again.
- **The capture stays open** between those dictations (`WebViewDictationEngine.keepsCaptureOpen`). The page keeps
  capturing, and up to 12 s of audio said in between goes to the next dictation, so the mic indicator doesn't flicker
  and nothing is lost. A held capture with no new dictation closes after 8 s.
- **It ends** with "stop", ✓, ✕, leaving the field or hiding the keyboard.
- Setting: Settings › Dictation › While You Speak › **Double-Tap 🎤 for Open Mic** (on).

## Simulator testing

Debug builds only:
- `debug.syntheticTranscript` (set by the app's `--synthetic-transcript <script>`) makes dictation "hear" a script:
  - a word every 0.32 s;
  - "|" is a 1.6 s pause;
  - "/" ends one dictation's part.

  The real live path runs: caption, marked text, spotter, open-mic restarts.
- `--notes-test` shows a Notes-like full-screen text view.
- `diagnostics.voiceTrace` logs what the host shows at each step.
- `diagnostics.liveTextSkipHostCheck` turns off the host check.

Demos are in `build/demos/voice/` (gitignored).

## Needs a device

- **Typing while dictating**, in Notes, Messages and Safari (text fields and web editors): the words stay on the first key;
  the first and a held delete; the final text landing back in place (`adjustTextPosition` + deletes in one turn, on a web
  page too); a tap elsewhere; memory with a cleanup and a Parakeet pass per piece.
- **The host matrix for marked text** (05 §2.7): Messages, Mail, Notes, Safari, WhatsApp, Slack, Gmail, Notion,
  Google Docs. Does the context leave marked text out there too, and is the lost-delete quirk the same?
- **Commands from real speech:** the false-trigger rate, and whether DictationTranscriber's caption is quiet enough at
  a pause for the 1 s rule.
- **Foundation Models rewrites in the keyboard**, and their latency.
- **Open mic on a device:** the held capture's mic indicator, battery, and the gap audio reaching Parakeet.
