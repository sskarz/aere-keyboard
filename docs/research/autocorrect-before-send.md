# Autocorrect before a message is sent (2026-12-23)

Code: `insertCorrection`, `insertCorrectionThenReturn` and `flushPendingReturn` in `AereKeyboard/KeyboardViewModel.swift`,
`FieldTraits.mayBeWebField`. Tests: `CorrectedReturnTests` (in `AutocorrectBehaviorTests.swift`), `PauseCommitTests`.

**Question:** can a misspelled last word be fixed as the message is sent, without the keyboard changing text on its own
after a pause?

**Short answer (iPhone 17 Pro simulator, iOS 27.3, Debug):**
- **With the app's own Send button: no.** The app has read its text before the keyboard hears anything.
- **With the keyboard's return key: yes in native fields that send on return.** It used to leave "good morning" and a
  new line in the field. Now the return goes in one main-loop turn after the corrected word, and the message is sent.
- **In web pages return stays as it was:** the word is fixed, the message is not sent.

## The pause fix, removed

A correction used to go in 700 ms after the last letter, so that a Send button would find it done. It changed words while
people were still looking at them. The rule since: **the keyboard never edits text on a timer.** A correction needs a key
(space, punctuation, return) or a tap on the suggestion bar, which still offers it however long the pause was.

## What a Send button tap looks like from the keyboard

A throwaway chat screen and a keyboard that logged every callback and notification, on one clock. "good morfing" was
typed, then Send was tapped. Two runs per row: the app read its text at once, or one main-loop turn later. Times are from
that read.

| Field, and what the app does before it reads | First callback in the keyboard | Text sent |
| --- | --- | --- |
| `UITextView` | 2.6 ms after | good morfing |
| `UITextField` | 4.0-4.4 ms after | good morfing |
| `UITextView`, `unmarkText()` | 2.6-3.1 ms after | good morfing |
| `UITextView`, `reloadInputViews()` | 3.5-4.4 ms after | good morfing |
| SwiftUI `TextField`, one line | 5.5-5.6 ms after | good morfing |
| SwiftUI `TextField`, `axis: .vertical` | 6-52 ms after | good morfing |
| `UITextView`, tells its `inputDelegate` the selection changed | 2-4 ms before | good morfing |
| `UITextView`, resigns first responder and takes it back | 21-40 ms before | good morfing |

The first callback is always `textWillChange` with `textDidChange`. In the first six rows it is the app clearing the
field, so the message is already gone. The touch itself reaches the keyboard in no form. Only the last row also brings
`viewWillDisappear`, 11-34 ms before the read.

### Fixing the word at the first callback

Tried on every row with the app reading at once and 200 ms later:
- Rows 1-6: the typo was sent, and **a stray "morning" was left in the emptied field**, also when the app waited 200 ms,
  because the callback comes from the clearing.
- `inputDelegate` row: the same when the app read at once; right with 200 ms.
- Resigning row: right both times. The keyboard can't tell this from someone closing the keyboard without sending.

A keyboard can't know which kind of app it is in, so this is unsafe and was left out.

**Messages** (one run, only listening): nothing until the field was already empty. Its return key is the default one, not
Send. When Messages reads its text can't be seen from outside.

## The return key

Apps that send on return look for a change that is exactly a line break (`shouldChangeTextIn`), or get
`textFieldShouldReturn` / `onSubmit`. iOS gives the app **all edits a keyboard makes in one main-loop turn as one
change**, here "morning\n", and none of the three fields sent it. Two `insertText` calls in the same turn, or a zero
`adjustTextPosition` between them, are still one change. A return on the next turn arrives alone.

Half of the runs typed "good morfing", half "teh".

| Field | One change | Return on the next turn |
| --- | --- | --- |
| `UITextView` | not sent, "good morning\n" left | sent right, 24 of 24 |
| `UITextField` | not sent, "good morning " left | sent right, 24 of 24 |
| SwiftUI, one line | not sent, "good morning " left | sent right, 24 of 24 |
| SwiftUI, `axis: .vertical` | new line | new line (it never submits on return, also with nothing to correct) |
| Web `textarea` whose page sends on Enter | not sent, "good morning\n" left | **0 of 12**: "good " was sent, "morning" landed in the next message |

What keeps it safe:
- Only a return that commits a correction waits. Others go in at once, as before.
- The waiting return goes in first, once, before any later edit, suggestion, globe, dictation, or the keyboard going away.
- It is dropped when the document changed, when the field was emptied, or when the text is no recent state of the
  keyboard's own edits and doesn't end with the word. A host that is only behind keeps its return.
- Shadow text, shift and suggestions count the return at once.

**No undo after a return of its own.** Backspace right after a correction normally brings the typed word back, by
deleting the word and the key after it, and the bar offers the original whenever the cursor is back at the end of a
corrected word. A field that acts on return can keep its text and add no line break (Go, a live search, a plain form
field), and the keyboard isn't told: its record says "good morning\n", the field has "good morning". Undoing there
deleted one character too many and left "goodmorfing". Whether the proxy gets it right depends on the field. In a
`UITextField` on the simulator, after return and one backspace (the field has "good mornin"):

| `textFieldShouldReturn` | The proxy says | The bar's undo |
|---|---|---|
| `false` | "good mornin" | not offered |
| `true` | "good morning" | offered, and left "goodmorfing" |

So a correction followed by a return of its own isn't kept for undo, and neither are the ones before it, which had the
same fault ("good the morning", back to "the", undo: "goodteh"). Backspace deletes one character, and the bar doesn't
offer the original. Losing that undo is better than eating text. Space, punctuation and web fields keep theirs.

**Limit.** When the last word needed no correction, return has always gone in alone, and older corrections keep their
undo. In a field like the second one above, going back to one of them and tapping undo still deletes one character too
many. That was so before this change.

### Why web pages keep the single piece

In WebKit the return overtook the word: `keydown` Enter came first, "morning" about 160 ms later. Waiting until the
field shows the word isn't possible:
- The keyboard's own edits are not echoed: no `textDidChange` after any of 744 typed keys, in any field.
- `documentContextBeforeInput` is the keyboard's own prediction until then. It said "good morning\n" in a `UITextField`
  that never held a line break.

A fixed delay would only make the lost word rarer, so it was not used.

**How a web field is recognized:** WebKit sets `autocorrectionType` to `.yes` or `.no` on every field
(`_updateTextInputTraits` in `WKContentViewInteraction.mm`), where other apps leave `.default`. With `.no` Aere corrects
nothing, so `.yes` covers every web field that matters. A native app that sets `.yes` itself keeps the old behavior too
(checked with a `UITextView`: not sent).

Checked on the simulator: a `textarea` and a `contenteditable` in a `WKWebView` report `.yes`; `UITextView`,
`UITextField` and both SwiftUI fields report `.default`. With the finished code the web page kept 12 of 12 corrected
lines whole in the field and sent nothing by itself.

## Limits

- Simulator only (iPhone 17 Pro), no device. Test screens of our own, plus one run in Messages; no third-party chat app.
- The web page ran in a `WKWebView`. Safari was not run.
- Two runs per Send button row; the times show the order, not exact delays on a phone.
