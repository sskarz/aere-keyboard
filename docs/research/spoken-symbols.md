# Spoken punctuation and emoji (2026-11-23)

Saying "question mark", "new line" or "laughing emoji" should put "?", a line break or 😂 into the text, the way
Apple's own dictation does. Before this change most of that never reached the field. This note covers what Apple
supports, what each engine really writes, why it broke, what was built, and the known limits.

## What Apple's dictation supports

Apple's iPhone User Guide, "Commands for dictating text" (iOS), lists:

- **Punctuation and symbols:** "period", "comma", "exclamation point", "question mark", "colon", "semicolon",
  "dollar sign", "hashtag".
- **Quotes and brackets:** "open parenthesis", "close parenthesis", "quote", "end quote" (curly quotes).
- **Line breaks:** "new line", "new paragraph".
- **Formatting:** "cap", "caps on/off", "all caps", "no caps on/off", "no space".
- **Emoji:** "<name> emoji" in some languages ("heart emoji", "car emoji"). Its table names smiley, halo, laugh out
  loud, heart eyes, amazing, yum, congrats, goofy, sick, scream, hug, fingers crossed, purple heart, cheers,
  celebrate, speech balloon, puppy, music, rainbow and present.
- **Automatic punctuation** "for some languages", with no details.

Apple's Siri dictation model (`DictationTranscriber`) also accepts "full stop", "exclamation mark", "dash", "dot dot
dot", "open quote … close quote", "at sign", "ampersand" and "smiley face" (→ ":-)"). See the probe below.

## What each engine writes (measured)

Clips were made with `say -v Samantha` at 16 kHz. The Apple models ran on this Mac through `SpeechAnalyzer` (the
same modules and presets as the keyboard). Parakeet ran through the keyboard's own loading code in the Simulator
(`ParakeetRoutingTests.testRealModelTranscribesAClipWhenProvided`, CPU). The probe and clips are in
`build/spoken/` of the worktree (not committed).

| Said | Parakeet (default final text) | SpeechTranscriber (Apple final text) | DictationTranscriber (live caption) |
|---|---|---|---|
| "Are you coming tonight question mark I am laughing emoji" | `Are you coming tonight question mark I am laughing emoji.` | `Are you coming tonight? I am laughing emoji.` | `Are you coming tonight? I am laughing emoji` |
| "… how are you period new line see you soon exclamation point heart emoji" | `Hello Kama how are you period new line see you soon exclamation point heart emoji.` | `Hello, how are you? New line, see you soon! Point heart emoji.` | `Hello, how are you.⏎See you soon! Heart emoji` |
| "It took a long period of time to build a comma separated list" | `… long period of time to build a comma-separated list` | `… long period of time to build a comma separated list.` | `… long period of time to build a, separated list` |
| "That was hilarious crying emoji thumbs up emoji fire emoji" | `That was hilarious crying emoji thumbs up emoji fire emoji.` | `That was hilarious, crying emoji, thumbs up, emoji, fire emoji.` | `That was hilarious crying emoji thumbs up emoji fire emoji` |
| "That is great exclamation mark I will be there at six period" | `That is great exclamation mark I will be there at 6 period` | `That is great exclamation mark. I will be there at 6 period.` | `That is great! I will be there at six.` |
| "Dear Sam new paragraph thanks for the gift full stop smiley face" | `Dear Sam New Paragraph Thanks for the gift full stop smiley face` | `Dear Sam, new paragraph, thanks for the gift full stop smiley face.` | `Dear Sam⏎⏎Thanks for the gift. :-)` |
| "Three things colon eggs semicolon milk dash and bread dot dot dot" | `3 things colon egg semi colon milk dash and bread dot dot dot` | `Three things colon eggs, semicolon milk dash and bread dot, dot, dot.` | `Three things: eggs; milk – and bread…` |
| "He said open quote hello close quote and left" | `He said open quote hello close quote and left` | `He said open quote, hello, close quote, and left.` | `He said "hello" and left` |
| "I had a question mark on it and you put a period at the end" | words, unchanged | words, unchanged | words, unchanged |
| "… at sign example dot com hashtag blessed dollar sign 50 open paren maybe close paren" | `… sanskar at signexample.com hashtag blessed dollar sign50 open paren maybe close parenth.` | `… at signexample.com hashtag blessed dollar sign 50 open paren may be close paren.` | `… sanker@example.com #Bless $50 (MayBe)` |

With the `.emoji` option, which the keyboard's preset does not set, `DictationTranscriber` writes "laughing emoji" as
😆 and "crying emoji" as 😢, not the 😂 and 😭 people expect.

## Why it didn't work before

`DictationTextFormatter.applySpokenCommands` ran in `KeyboardViewModel.finishDictation(with:)` on every engine's
final text. It knew 13 phrases (period, full stop, comma, colon, semicolon/semi colon, question mark, exclamation
point/mark, new/next line, new/next paragraph). Per path:

- **Parakeet (the default final text)** writes every command as plain words. Those phrases converted, but nothing
  else did (no quotes, brackets, dash, hyphen, ellipsis, apostrophe, @ # $ % &, and no emoji). The formatter always
  converted, so content broke: "I had a question mark on it and you put a period at the end" became `I had a? On it
  and you put a. At the end`, and "a long period of time … a comma separated list" became `a long. Of time … a,
  separated list`.
- **SpeechTranscriber (Apple final text)** converts a few commands itself ("question mark" → "?", sometimes
  "exclamation point" → "!" with a stray "Point" left behind). It writes the rest as words inside its own commas
  ("dot, dot, dot.", "thumbs up, emoji,"). Same gaps as Parakeet, plus the leftover "Point".
- **DictationTranscriber (the fast live caption)** converts punctuation itself, including false positives ("a,
  separated list"). The caption never went through the formatter, so "laughing emoji" showed as words.
- **Cleanup.** The emoji never existed, so the model had none to keep. Casual's instructions said "no exclamation
  marks … or emoji", and its rules (`casualText`) turn every "!" into a comma or drop it, so even a spoken
  "exclamation point" was lost. On the real model, Casual even dropped the leftover word "emoji" ("i am laughing").

On the 18 spoken-symbol dictations below, main kept every spoken symbol in 1 of 18 (Remove Fillers) and 0 of 18 in
every other style.

## What was built

### One deterministic pass for every engine: `AereKeyboard/SpokenSymbols.swift`

`DictationTextFormatter.applySpokenCommands` (the same seam, so `finishDictation` is unchanged) now calls
`SpokenSymbols.apply`. The pass tokenizes the text, finds commands, decides whether each one is really a command,
and then renders the result:

- **Punctuation** (`SpokenSymbols.commands`): period/full stop, comma, question mark, exclamation point/mark, colon,
  semicolon/semi colon, ellipsis/dot dot dot, dash/en dash (" – "), em dash ("—"), hyphen, open/begin/start quote,
  close/end quote/unquote, and "quote … unquote". Also open/close/left/right paren(thesis), open/close bracket,
  apostrophe ("Sam apostrophe s" → "Sam's"), at sign ("sam at sign example dot com" → "sam@example.com"),
  hashtag/hash sign, dollar sign, percent sign, ampersand, dot com, and new/next line and paragraph.
- **Emoji:** "<name> emoji" (also "emojis", "emoticon") with the longest name, up to six words, that resolves. Names
  are looked up in a small spoken-alias table (`emojiAliases`: laughing → 😂, crying → 😭, heart → ❤️, smiley → 🙂,
  100/one hundred → 💯, plus Apple's listed names), then the typing strip's Hex-style words (`EmojiSuggester.curated`),
  then the bundled emoji catalog's CLDR names (`emoji.json`: "thumbs up", "skull", "face with tears of joy",
  "avocado"). The catalog lookup also tries the name with "face" added and without a plural "s". The fixed phrases
  "smiley face", "winky face", "frowny face" and "kissy face" need no "emoji". Determiners, adjectives and verbs never
  name an emoji ("the perfect emoji", "I love emoji").
- **Command or content.** A punctuation word stays a word right after an article, possessive or qualifier ("a
  period", "the comma", "her period started", "the Oxford comma", "a trial period") or before "of" or a noun it
  qualifies ("the period of time", "comma separated", "colon cancer", "dash home"). "comma-separated" is one word. The
  engines' own commas and periods mark pauses, so a command after one always converts. A prefix symbol needs a real
  word after it ("hashtag is trending" stays words). "quote" alone opens a quote only when an "unquote" or "end quote"
  follows. A capitalized second word is a name ("question Mark").
- **What the engine already wrote** is absorbed, never doubled. "Really? Question mark." gives "Really?", "Hello,
  comma, world." gives "Hello, world.", "soon! Point" gives "soon!", and "50% sign" gives "50%".
- **Spacing and capitals**, around inserted symbols only: no space before `. , ? ! : ; … % ) ]` and one after, none
  inside quotes and brackets, none around `- ' @ —`, none after `# $`, and spaces around `& –`. A capital follows an
  inserted sentence end or line break. An engine's final period right after a final emoji is dropped. The rest of the
  text stays exactly as recognized, and the pass is idempotent.
- **The marks for the cleanup:** the final pass records each "!", "?" and "," it put in, with the two words before
  it (`DictationSpokenMarks`, in `DictationTextFormatter.swift`).

### The live caption: `WebViewDictationEngine.swift`

Each live result goes through `SpokenSymbols.apply(text, loadsCatalog: false)` before the bar or Scribble note shows
it. The caption therefore shows "?" and 😂 as soon as they are recognized, with the same glyphs the final text gets.
It never parses the emoji catalog on the main thread: it only prewarms it, and the alias and Hex tables cover the
common names. The "Paste Dictation" chip preview uses the same call (`KeyboardView.swift`, outside the Scribble code).

### Cleanup keeps them: `DictationCleaner.swift`

- **The prompt** gets a one-line hint only when the transcript has emoji: "Keep the emoji 😂 exactly where the speaker
  put it." (`emojiHint`, not for Custom). Casual's task now says "no emoji the transcript doesn't have" instead of
  "no … emoji".
- **The output check** rejects an answer that writes an emoji back as words ("spelled out an emoji"). In Remove
  Fillers and Casual it also rejects an answer that loses a dictated line break or one of `" ( ) [ ] @ # $ % &`
  (`keptSymbols`). The rule-based text, which keeps them, is inserted instead.
- **`finish`**, for every style but Custom, whose instruction may say "no emoji":
  - `droppingAddedEmoji` removes emoji the model made up.
  - `restoringEmoji` puts back a dictated emoji the model dropped. It goes after the same words, or at the end if
    those words are gone, like the existing `restoringQuestionMarks` and `restoringAcronyms`.
  - `restoringSpokenMarks` puts back a spoken "!", "?" or ",". In Remove Fillers and Casual it goes after the same
    words. The restructuring styles get it back only where the rewrite ends a sentence anyway ("That is great." →
    "That is great!"), never in the middle of a merged sentence.
- **Casual** stays lower case with commas only, and keeps emoji and the "?" and "!" said as commands. A "!" the engine
  added on its own is still dropped. **A spoken "period" in Casual follows the commas-only rule:** mid-text it becomes a
  comma, and at the end it is dropped. That includes a period before a final emoji: "thanks for the gift period
  smiley face" → "thanks for the gift 🙂". A spoken "semicolon" or "dash" in Casual also becomes a comma, as before.
- **Rambler self-corrections** still resolve: "we meet at 5, actually nevermind, let's do 6 thumbs up emoji" → "we
  meet at 6 👍" in every style, and the regression sets below are unchanged.

## Before / after

| Engine text (what the pass receives) | Before (main) | After |
|---|---|---|
| `Are you coming tonight question mark I am laughing emoji.` (Parakeet) | Remove Fillers: `Are you coming tonight? I am laughing emoji.` | `Are you coming tonight? I am 😂` |
| `That was hilarious, crying emoji, thumbs up, emoji, fire emoji.` (SpeechTranscriber) | words | `That was hilarious 😭 👍 🔥` |
| `Hello, how are you? New line, see you soon! Point heart emoji.` (SpeechTranscriber) | `Hello, how are you?⏎See you soon! Point heart emoji.` | `Hello, how are you?⏎See you soon! ❤️` |
| `I had a question mark on it and you put a period at the end` | `I had a? On it and you put a. At the end` | unchanged (words) |
| `It took a long period of time to build a comma separated list` | `It took a long. Of time to build a, separated list` | unchanged (words) |
| `He said open quote, hello, close quote, and left.` | `He said open quote, hello, close quote, and left.` | `He said "hello" and left.` |
| `Email me at sanskar at sign example dot com hashtag blessed dollar sign 50 open paren maybe close paren.` | words | `Email me at sanskar@example.com #blessed $50 (maybe).` |
| Casual, `That is great exclamation mark I will be there at 6 period` | `that is great, i will be there at 6` | `that is great! i will be there at 6` |
| Casual, `Happy birthday Sam party emoji can't wait to see you exclamation point` | `happy birthday sam party emoji can't wait to see you` | `happy birthday sam 🎉 can't wait to see you!` |
| Casual, `Did you see the game last night question mark skull emoji` | `did you see the game last night? skull` | `did you see the game last night? 💀` |
| Casual, `Dear Sam new paragraph thanks for the gift full stop smiley face` | `dear sam⏎thanks for the gift` | `dear sam⏎⏎thanks for the gift 🙂` (model lost the paragraph, so the rules' text was used) |

## Results on the real on-device model

Harness: `build/spoken/rambler` (a copy of the Rambler harness; `SETS=sym` runs the engine text through the pass and
then the cleanup, greedy decoding, macOS on this Mac). There are 18 spoken-symbol dictations, built from the measured
engine output above plus natural ones. A case passes when every required symbol and word is in the final text and no
false positive is.

| Style | main | this branch | What still misses |
|---|---|---|---|
| Remove Fillers | 1/18 | 18/18 | none |
| Casual | 0/18 | 17/18 | #8: the model drops "to build a comma separated list" (main drops it too) |
| Polished | 0/18 | 16/18 | words condensed away ("laughing", "period of time") |
| Professional | 0/18 | 17/18 | the quotes in a reworded sentence |
| Concise | 0/18 | 15/18 | the condensing drops "That is great!" and "Hello, how are you?" entirely |
| Bullet List | 0/18 | 14/18 | bullets drop "!" / "?" / quotes inside reworded items |
| Custom ("Talk like a pirate") | n/a | emoji not forced | by design: the user's instruction rules |

Emoji survive every style but Custom in all 18 dictations. The remaining misses are the restructuring styles
rewording a sentence that held a "!", "?" or quote, which those styles are allowed to do.

**Rambler regression** (the self-correction and negative sets from docs/research/rambler-cleanup.md: corr, neg,
hcorr and hneg, 66 dictations), run on the same model with main and this branch:

| Style | Build | Accepted | Corrections resolved | Content kept | Questions | Casual format violations |
|---|---|---|---|---|---|---|
| Casual | main | 52/66 | 29/44 | 64/66 | 9/9 | 0 |
| Casual | this branch | 55/66 | 30/44 | 65/66 | 9/9 | 0 |
| Remove Fillers | main | 51/66 | 27/44 | 63/66 | 7/9 | 0 |
| Remove Fillers | this branch | 51/66 | 27/44 | 63/66 | 7/9 | 0 |

Only Casual's instructions changed for a dictation without emoji ("no emoji the transcript doesn't have"). Its small
gains are within run-to-run noise; nothing regressed. The branch's Casual latency in that run (1.46 s on average) is
not comparable: it ran while the Simulator test suite used the CPU.

## Known limits

- **No word timings.** The pass judges a pause from the engine's own punctuation and from the words around a command,
  not from audio timing. Word timings don't reach `finishDictation(with:)`, which takes a string, and Parakeet's
  output has no punctuation at command words. "a long period" with nothing after it stays a word. "the wait was long
  period" (meant as a command) also stays a word, because "long" qualifies "period" (`qualifiers`).
- **Engine mishearings** aren't guessed at. Parakeet heard "comma" as "Kama", glued "at signexample.com" and "dollar
  sign50", and SpeechTranscriber heard "emoji" as "MOG" with the synthetic voice. Real voices may do better or worse.
- **A command the engine fully converted itself** can't be told from its own punctuation. If SpeechTranscriber turns
  "exclamation point" into "!" with no leftover word, Casual drops that "!" like any other the engine added.
  Parakeet, the default, never converts, so this only affects the Apple final-text fallback.
- **Quotes are straight** (`"`), matching `DictationTranscriber`. Apple's keyboard dictation writes curly quotes.
- **Not built:** "cap", "all caps", "no space" and similar formatting commands, "smiley"/"frowny" as text emoticons,
  and skin tones (an emoji gets its default yellow, not the tone last picked in the emoji keyboard).
- **Restructuring styles** may still reword away a sentence's "!" or "?". The mark only comes back where the rewrite
  ends a sentence after the same words.
- **The live caption** shows the alias and typing-strip names at once. A name found only in the catalog appears once
  the catalog has loaded (it is prewarmed on first need); the final text always resolves it.
- **On a real iPhone, still to check:** Parakeet and SpeechTranscriber on real voices (the clips above are synthetic),
  the caption updating while speaking, and the on-device model on the iPhone (the harness ran the same system model
  on macOS).
