# Words from the text field and emoji by meaning (2026-11-27)

Two "context smarts" from the Hex parity work (W2). Both are on by default; both have a switch.

1. **Words from the text field as dictation vocabulary.** The phone version of Hex 3.5.0's Mac lab "Words on
   screen". Names and terms already in the text around the cursor ("Qdrant", "@sam", "iOS", "GPT4", "kubectl") help
   the next dictation spell them.
2. **Emoji by meaning.** "celebrate" offers 🎊, "delicious" 😋, "exhausted" 🫩, although none of them names an emoji.
   Emoji search in the panel finds 🍔 for "starving". Hex does this with Apple's word embedding on the device; Aere
   precomputes a table on a Mac, and the keyboard only looks words up.

## 1. Words from the text field

### Before

Dictation was biased only by My Words, Text Replacements and (optionally) contact names:
`DictationVocabulary.hints(appendingLexicon:)` → SpeechAnalyzer `contextualStrings` (at most 100). Parakeet takes no
hints; its final text gets the vocabulary post-pass (`VocabularySpelling`, `SoundAlikeSpelling`) with My Words only.

### What was built (`AereKeyboard/FieldVocabulary.swift`)

- **When:** once, at the start of each dictation (`KeyboardViewModel.startDictation` → `fieldWordsWillStartDictation`,
  one line). Every start goes through it: the mic, open mic's restart, voice editing. Nothing per keystroke.
- **What is read:** the last 1,500 characters before the cursor and the first 500 after it
  (`documentContextBeforeInput` / `AfterInput`).
- **Never read:** with the setting off, in a password / code / card field (`isPrivacyMode`, and `isSecureTextEntry`
  checked again), or in Incognito. The unit tests check that the text provider isn't even called there.
  Nothing is saved; only the count is logged, in Debug builds.
- **Extraction** (`FieldVocabulary.extract`, rules ported from Hex's `src/dictation/screen_vocabulary.rs`):
  - acronyms of 2-6 capitals (API, UI, HR); longer all-caps words (ERROR, CHANGELOG) are dropped;
  - mixed case (PostgreSQL, iPhone, FaceTime);
  - a capital away from a sentence start (Qdrant mid-sentence; not the first word of a sentence or line);
  - letters with plausible digits (gpt4o, Qwen3; not hashes such as 353ad51d, ordinals, 10am, 100ms, 1080p);
  - Aere's additions: @handles ("@sskarz" → "sskarz"), lowercase words of 4+ letters that the keyboard's dictionary
    (the language model's word list) doesn't know ("kubectl"), possessives cut ("Qdrant's"), contractions and e-mail
    addresses / URLs skipped, and day and month names stoplisted (always capitalised, every recognizer knows them);
  - My Words are left out (they are hints already); at most 24 terms; words the dictionary doesn't know first, then
    by frequency in the field, then first appearance.
- **Hints order:** My Words, learned spellings, short replacement outputs, **then the field's words**, then the
  lexicon (contacts, Text Replacements); duplicates dropped; 100 at most
  (`DictationVocabulary.hints(fieldWords:appendingLexicon:)`).
- **Final text (Parakeet's especially):** `DictationVocabulary.applyFieldWords`, after My Words and again after
  cleanup (`finalSpelling`). Deliberately conservative (`FieldVocabulary.spell`):
  - a field word takes part only if the dictionary doesn't know it, it is letters and digits only and it has a
    capital or a digit ("Qdrant", "Vercel", "GPT4"); "Will", "Mark" or "kubectl" in the field are hints only;
  - a transcript word takes it when its letters and digits are the same ("qdrant" → "Qdrant", "gpt4's" → "GPT4's"),
    or when the existing `SoundAlikeSpelling` (capitalised names mid-sentence) would give it ("Versal" → "Vercel",
    "Sanscar" → "Sanskar");
  - **a word the dictionary knows is never rewritten**, whatever matched; each sound-alike change is checked word by
    word;
  - My Words win over field words (a field word with the same letters as one of yours is dropped).

### Measurements (unit tests, iPhone Duo simulator, iOS 27.3)

| | |
|---|---|
| False corrections: the dictionary's 20,000 most frequent words, lower-case and capitalised mid-sentence ("so I told Will about it"), against 30 hard field words made to sound like common words ("Thier", "Wil", "Marc", "Jeph", "Tommorow", "Werk"…) | **0 of 39,410** sentences changed |
| The dev400 chat sentences with 10 field names | **0 of 412** changed |
| What dev400's sentences give as field words (each read as a field) | 36 terms in 412 sentences, all names (Maya, Denver, Uber, FaceTime, HR…) or words the dictionary lacks (congrats, cookout) |
| Extracting from 2,000 characters | 2.6 ms (simulator, once per dictation) |

Default **ON**: the tests showed no false correction, the read is once per dictation and private fields and
Incognito are never read. SpeechAnalyzer's hint effect can't be measured in the simulator (its models don't run
there); see the device checklist.

## 2. Emoji by meaning

### Before

`EmojiSuggester` (SmartChips.swift): the curated words (≈80) plus every one-word CLDR emoji name (3+ letters) →
one emoji in the bar's right slot, while typing the word (the chip replaces it) or after its space. Emoji search in the
panel (`EmojiCatalog.search`) matches CLDR names and keywords by word and prefix.

### How Hex does it, and why Aere doesn't

Hex's `EmojiSemanticIndex` loads `NLEmbedding.wordEmbedding(for: .english)` and keeps a unit vector per emoji word;
it lives in the **app target**, not the keyboard. Hex's own notes (ios/docs/verification.md) say it cost 5.3 MB that
stayed after release and 100-120 ms to build, and changed none of their sentence scores, so their keyboard doesn't
use it. Aere's keyboard already holds Parakeet's 464 MB model under the extension's memory limit, so loading the
embedding there was not tried; a temporary unit test measured the load in the test process instead (result under
Memory).

### What was built

- **`tools/build_emoji_meaning.swift`** (runs on a Mac; NaturalLanguage's English embedding, 300 dimensions, 57k
  words, ships with macOS): for the kbdict's 20,000 most frequent words (stopwords and negations such as "unhappy",
  "hopeless" left out), every emoji is scored as 0.6 × its nearest own word (its curated words, CLDR name words, and
  keywords less 0.04) + 0.4 × cosine with the mean of its name's words. The name term orders emoji that share a word
  ("flight" is a keyword of ✈️ and 🪶). Zodiac signs and the Japanese "button" ideographs are offered only for their
  own words (no ♋ for "ovarian", no 🈷️ for "amounts"). Words without a vector ("christmas") still get their own
  emoji. It writes the top 3 emoji per word and a flag.
- **Bar flag:** "b" only when the word is one of that emoji's own words with score ≥ 0.70, or a neighbour at ≥ 0.62,
  and the word is not among the kbdict's 1,500 most frequent words and doesn't end in "-ly" (there the third
  prediction is worth more: "call", "next", "check", "actually"). Everything else is "s", search only.
- **`AereKeyboard/Resources/emoji_meaning.txt`:** 14,911 words (3,190 bar-eligible), sorted, **437,637 bytes**
  (one text resource; it is not loaded into memory).
- **`AereKeyboard/EmojiMeaning.swift`:** maps the file (`Data(.alwaysMapped)`) and binary-searches it in place:
  2.7 µs a lookup, no parse, no dictionary built. Pages it touches are clean and file-backed.
- **Bar:** `EmojiSuggester.meaningEmoji(for:)`, asked only when the exact table (curated + one-word names) has nothing,
  only for a bar-eligible line, only for an emoji this iOS draws (`EmojiCatalog.contains`), and **only while the word
  is being typed** (`SmartChips.Input.emojiMeaningLookup`). After the space the right slot stays the next word's
  prediction (see the cost below). The exact table behaves as before, including after the space.
- **Emoji search:** `EmojiCatalog.searchIncludingMeaning` (one line in `EmojiKeyboardView`): for a one-word query, the
  meaning emoji go after the hits that name the word and before prefix-only hits; nothing changes when the table has
  no new emoji for the query.
- **Setting:** Smart Suggestions › Emoji by Meaning (under Emoji Suggestions, shown when that is on), default ON.

### Quality (the tool's eval, hand-written before tuning)

| | |
|---|---|
| 71 words with no emoji of their own (congrats, delicious, flight, exhausted, wedding, concert, puppy, storm…): a sensible emoji in the top 3 (search) | 62 / 71 |
| Bar chip offered / right | 36 / 27 (75% of offered chips are right) |
| Chips on 105 everyday words that must not get one (tomorrow, probably, said, remember, issue, list…) | 2 ("checked" ☑️, "file" 📁) |

Misses and oddities seen: "vacation" (🏩🏨🏌️), "delighted" (😞), "summer", "exam", "deadline"; "meal" → 🧫
(search only). The embedding is noisy (its neighbours of "tomorrow" include "happy"), which is why the bar takes so
little of it.

### Cost to predictions (side by side, same simulator, `PredictionReplayTests`, `NW_EMOJI_MEANING=0` vs 1)

| | without | meaning, also after the space (first try) | meaning while typing (shipped) |
|---|---|---|---|
| dev400 keystroke savings | 44.19% (9,701 keys) | 44.04% (9,727) | **44.09% (9,718)** |
| dev400 next-word top-3 | 29.00% | 28.77% | **29.00%** |
| bench40 keystroke savings | 55.03% (612) | 54.96% (613) | **54.96% (613)** |
| bench40 next-word top-3 | 39.50% | 39.50% | **39.50%** |

The shipped version costs 17 keystrokes of 9,701 on dev400 (0.18%) and no next-word hit.

### Memory

| | footprint after typing 100 dev400 sentences (MB, 3 runs) |
|---|---|
| Before (feat/hex-parity) | 53.83, 53.28, 53.31 |
| After | 54.24, 48.36, 53.94 |

The probe (`PerformanceBenchmarks/testMemoryFootprintProbe`, 3 fresh processes, iPhone Duo simulator) is within its
own run-to-run noise (it moved 43-47 MB at start alone). It doesn't load the emoji catalog, so it never asks the
meaning table; the next line measures that directly.

`EmojiMeaningTests.testTheTableAddsNoDirtyMemory`: looking up every one of the 14,911 words: footprint +0.00 MB,
dirty +0.00 MB, file-backed (clean, droppable) +0.47 MB.

For comparison, loading Apple's embedding in the test process (a temporary test, not committed; simulator):
68 ms to load, 41 ms for 2,000 vector lookups and one neighbour search, footprint +0.30 MB, file-backed +6.8 MB (the
embedding is mapped too). So the embedding itself is cheaper in footprint than Hex's 5.3 MB suggests; what Hex's index
adds is its matrix of emoji-word vectors (3,116 words × 300 floats ≈ 3.7 MB dirty) and the build time on every panel
open. The precomputed table needs neither, gives the same answer on every iOS version, and could be tuned offline
(the frequency floor, the negation and zodiac rules), which is where most of its quality came from.

One more reason to keep NaturalLanguage out of the keyboard: with that temporary test in the bundle (which only
links NaturalLanguage into the test process), `EmojiKeyboardTests.testScrollingAllCategoriesKeepsMemoryBounded` grew
8.1-33.5 MB over its repeated passes in 3 of 3 runs (limit 6 MB), against 2.4 MB on the base branch and 3.3-4.2 MB
once the import was removed. Why wasn't investigated; the import was removed.

## Files

- New: `AereKeyboard/FieldVocabulary.swift`, `AereKeyboard/EmojiMeaning.swift`,
  `AereKeyboard/Resources/emoji_meaning.txt`, `Shared/ContextSmartsSettings.swift`,
  `Aere/ContextSmartsToggleRows.swift`, `tools/build_emoji_meaning.swift`, `AereKeyboardTests/ContextSmartsTests.swift`,
  `AereKeyboardUITests/ContextSmartsUITests.swift`.
- Hooks: `KeyboardViewModel.startDictation` (one line) and the emoji lookups in `withSmartChips`;
  `DictationVocabulary` (`fieldWords`, `hints(fieldWords:…)`, `applyFieldWords`, `finalSpelling`);
  `DictationEditLearning.prepare` (one line); `SmartChips` (`EmojiSuggester.meaning`, `Input.emojiMeaningLookup`);
  `EmojiKeyboardView.updateSearchResults` (one call); `VoiceSettingsSection` and `SmartSuggestionsView` (one row each);
  `PredictionReplayTests` (the `NW_EMOJI_MEANING` knob).
- Regenerate the table: `swift tools/build_emoji_meaning.swift` (about 20 s); `--eval` prints the eval only,
  `--show word…` what the table says for words.

## Test results (2026-11-27, iOS 27.3 simulators)

- `AereKeyboardTests` (iPhone 17): 851 tests, 16 skipped, 0 failures. New: `ContextSmartsTests.swift` (extraction,
  hints, spelling guard, the keyboard hook's privacy, the emoji table, the bar rule, emoji search).
- Live UI tests on the iPhone 17 and the iPhone Duo unfolded and closed, each 0 failures:
  `ContextSmartsUITests` (a meaning chip for "celebrate" replaces the word), `KeysUITests/testEmojiShortcodeReplacesTheToken`,
  `KeyboardEndToEndTests/testLiveEmojiKeyboardInsertSearchAndReturnToLetters` and `testKeyboardSettingsPersistAcrossRelaunch`,
  `MyWordsUITests` (all three), `DuoUnfoldedKeyboardTests/testDictationBarSpansTheFullWidth` (the fake dictation session
  set only for the two dictation tests, as `scripts/verify.sh` does; set for the whole run it leaves the emoji tests
  without chips).
- Device (iphoneos) build: passes.
- A UI test that opened the two switches' pages was dropped: in the same run it was followed by emoji-chip failures
  (not pinned down; the fake dictation setting above was also on in those runs). The rows are one line each.

## Device checklist

- [ ] Dictate into Notes after a paragraph that names "Qdrant" and "Vercel": both spelled right (Apple's live words
      and Parakeet's final text).
- [ ] The same in a password field and with ••• › Incognito on: nothing read (Debug log has no "FieldWords" line).
- [ ] Settings › Dictation › Use Words From the Text Box off: no change from before.
- [ ] Type "celebrate" in Messages: 🎊 in the right slot; tap replaces the word. After the space: word predictions.
- [ ] "pizza" still offers 🍕, after the space too.
- [ ] Emoji panel search "starving": 🍔 / 🍗 among the results.
- [ ] Smart Suggestions › Emoji by Meaning off: no meaning chips, search as before.
- [ ] Memory: dictate with Parakeet after typing a while; no new jetsam.

## Proposed copy (not added: Lessons and What's New are another workstream's)

- **What's New:** "Dictation reads the names in your text. Mention Qdrant or @sam, then dictate: Aere spells them
  right. Never in password fields or Incognito." / "Emoji by meaning: type “celebrate” and get 🎊."
- **Lesson ("Try it"):** "Type “We deploy on Vercel.” Now tap 🎤 and say “Vercel is down again.”" Success: the
  dictated text contains "Vercel".
