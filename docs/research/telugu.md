# Telugu in English letters

Most people type Telugu with English letters ("em chestunnav", "nenu repu vastanu bro") and mix it with English. Aere
types it as one more language, alone or beside English (bilingual typing). The text stays in English letters; nothing
is turned into the Telugu script.

**State (2026-12-29): written, not compiled or run yet.** Every number here comes from the Python build and from a
Python simulation of the decision rules on the shipped models. The Swift numbers (replays, memory, the time Telugu
takes to come in) belong in "To measure" below.

## What the person sees

- Languages page: "Telugu", with "In English letters"; Add Language lists "Telugu in English letters". With English and
  Telugu, Two-Language Dictation is off and says "Not available in Telugu".
- The keys are English's, the space bar says "English · Telugu". Nothing else is new.

## The problem: no standard spelling

"vastanu", "vasthanu" and "vasthaanu" are one word, and all are right. So:

- **A sound key** (`TeluguSpelling.soundKey`, twin of `sound_key` in `tools/langdata_te.py`) maps the spellings of a word
  to one key: doubled letters, th/t, dh/d, w/v, ee/i, oo/u. `telugu-sound-keys.tsv` holds pairs both are tested on.
- **One spelling is never corrected into another.** This also holds for a word one vowel away in sound ("bayaluderava",
  "bayalderava"). At most the other spelling is offered.
- **The bar shows one spelling of a word**: the person's own once they used it twice (`PersonalLanguage.spellings`), else
  the model's likeliest, in the letters typed so far.
- "You" forms get their other endings in the same spelling: "chesthunav" offers "chesthunava" and "chesthunaru".

## Words no list has

A list never has every spelling. The other languages keep an unlisted word only when no correction is close; for Telugu
that changes too many right words. A table of letter trigrams (`te_Latn.letters`, 20 KB, mapped) says how Telugu a
word's letters are, and that sets the price of leaving it alone:

    literal = 0.84 + 0.6 × 0.12 × nats(letters)      a correction must beat it by the usual 0.24

English candidates are compared on the same scale after the sentence's language prior. "chesthunnav" is cheap to keep;
"wathc" has letters Telugu doesn't use and is corrected.

Simulated on the shipped lists, one slip per word on dev400, and all Telugu words that English's list lacks:

| Rule | English fixes kept | Telugu changed, Dakshina | Telugu changed, our dev sentences |
|---|---|---|---|
| English alone | 100% | 19.5% | 40.3% |
| word list only (as the other pairs) | not recorded | 6.2% | 2.9% |
| **with the letter table (chosen)** | **98.8%** (1138/1152) | **1.3%** | **0.2%** |

Telugu alone, with the one-vowel rule: 167 of 247 slips in our dev sentences are fixed, 12 are changed to a wrong word, and 3 of 35 unlisted
words are changed (Dakshina: 131 of 208, 8, 37 of 1,431). Without the one-vowel rule: 190 of 247 fixed, 6 of 35 changed.
Keeping right words was preferred.

## Two languages in one sentence

`TypingLanguageEngine` decides per word, as for the other pairs, with these differences when Telugu is one of the two:
an unlisted word that looks Telugu counts as Telugu for the sentence's language; both languages' readings and the typed
word are compared on one scale; no multi-word fix may touch a Telugu word; "e" and "o" are words, and a lone "i" is only
capitalised in an English sentence. Telugu has no real-word correction, no accents, no homograph table and no iOS spell
checker (its checker would call every word wrong).

## Loading and memory

Telugu's files are read on a queue after the keyboard is on screen, never on the main thread, and only when Telugu is
typed now. **Until they are in, nothing is corrected** (a Telugu word can't be told from an English slip) and nothing is
learned; predictions show. They are let go when the keyboard hides. At a memory warning the caches go and the engine
stays. The four older languages load as before.

## Dictation

Unchanged. Telugu in English letters is a way of typing that no speech model writes, so dictation reads
`KeyboardLanguageSettings.dictation`, which leaves it out: English + Telugu dictates as English alone (v2, the iPhone's
locale), English + Spanish + Telugu as English + Spanish.

## The word model

`te_Latn.kbdict`: 3,899,876 bytes, 42,000 words, 247k bigrams, 65k trigrams, 9k 4-grams, sha256
`ac1145bea3fcaa69ea6a1adb85929b63f8845d5debf3e77e8e074248d1a95141`. `te_Latn.letters`: 19,699 bytes, sha256
`50a85ae944d0441f0937d544d9fbb160fcbfd3294f64d6ac7e507700b6924335`. Rebuild both with
`tools/fetch_language_data_intl.sh te`.

No free corpus of real Telugu chats exists under a licence we accept. The model is made of:

| Source | Lines used | Licence |
|---|---|---|
| Our own sentences (`tools/langdata/te.chat.txt`, 1,000 lines, each written in several spellings by rule) | 205,498 | our own |
| Our own verb forms, generated from a table | 500,000 | our own |
| IndicTalk Telugu (LingoIITGN), friends and family parts | 93,819 | CC BY 4.0 |
| MASSIVE 1.1 te-IN, train, put into English letters by our rules | 34,542 | CC BY 4.0 |
| Tatoeba Telugu, the same | 3,180 | CC BY 2.0 FR |

Pins (sha256): IndicTalk revision `b12b46f60b2ef4c146e8f59da0e258e98b192cf0`, `telugu.jsonl`
`180d738e88c536e4f1f7d1ddf8de2a7f5b38f1cd47fca2414b3469352c65c4b0`; MASSIVE 1.1
`4cba5faa11c71437928e17cb1b9b3d8b8e727e7ea363a3a9a8045e19c0491577`; Tatoeba Telugu export
`7cfa1953b97586dd163421501a2a506b8cf620ccc0644d8ebc2608f5b689cd9f`.

Not used in anything shipped: Dakshina (CC BY-SA 4.0; its romanized sentences only measure, outside the repository),
Aksharantar, Telugu-LLM-Labs, tenglish_dataset and UD TECT (share-alike, non-commercial or unclear terms).

685 words that are commoner as slips of English words were left out of the list.

## Test sentences

`telugu-dev.tsv` and `telugu-test.tsv`, 140 sentences each: Telugu, mixed, and English with a Telugu word, in several
spelling styles. A language model wrote them without seeing the training sentences; no Telugu speaker has checked them.
The build drops every training line that equals one or shares five words in a row with one. `telugu-test.tsv` is scored
once, at the end. About 20 everyday training sentences were added after seeing the example sentences of the design
mockup ("10 minutes lo vastanu", "nenu repu office ki…"), so those examples are not a measure of quality.

On telugu-dev the shipped model misses 6.2% of the words, and the next word is among its first three guesses 9.4% of
the time.

## To measure

- `TeluguTypingTests`, and the replays `testTeluguAloneReplay`, `testTeluguMixedReplay`, `testEnglishSentencesWithTeluguOn`.
- `testTeluguMemoryProbe` (`TEST_RUNNER_MEMORY_PROBE=1`, alone): English, English + Telugu at rest, peak, after hiding.
- The time until Telugu is in: `TypingLanguageEngine.lastLoad`, printed as `TELUGU-LOAD`.
- English alone and the four other pairs against main (`scripts/perf-judge.sh --locked`).
- Last: `testTeluguFinalSentences` (`TEST_RUNNER_TELUGU_FINAL=1`) and Dakshina's unused part.
