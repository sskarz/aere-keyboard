# Language data: Spanish, French, German, Portuguese

(Telugu in English letters, added later: `telugu.md`.)

Branch `feat/hp-w5a-langdata` (workstream W5a), 2026-11-27. This adds a language model, word list, accent-folding
map, English homograph list and held-out evaluation set for each of `es`, `fr`, `de` and `pt`, in the English
model's own format (kbdict v2). The typing engine and layouts (W5b) consume them; nothing here changes how English
behaves, and `en_US.kbdict` is byte-identical (sha256 `a58e7489…f0128`, checked by `LanguageDataTests`).

## What ships

| Language | Model | Bytes | Accent map | Homographs with English | Per-language total |
|---|---|---|---|---|---|
| Spanish (es-ES) | `es_ES.kbdict` | 5,699,897 | `es_ES.accents.tsv` 226,328 | `en_es.homographs.tsv` 36,050 | 5,962,275 |
| French (fr-FR) | `fr_FR.kbdict` | 5,519,887 | `fr_FR.accents.tsv` 324,589 | `en_fr.homographs.tsv` 116,566 | 5,961,042 |
| German (de-DE) | `de_DE.kbdict` | 5,499,890 | `de_DE.accents.tsv` 347,097 | `en_de.homographs.tsv` 70,524 | 5,917,511 |
| Portuguese (pt-BR) | `pt_BR.kbdict` | 5,679,890 | `pt_BR.accents.tsv` 218,024 | `en_pt.homographs.tsv` 68,708 | 5,966,622 |
| **Total** | | | | | **23,807,450** |

All in `AereKeyboard/Resources/`, in the keyboard and unit-test targets. Each language is under the 6 MB budget and
the four under 24 MB. The models are memory-mapped like English, so they are clean file-backed pages.

| | es | fr | de | pt |
|---|---|---|---|---|
| sha256 of the kbdict | `8fa5d1ad…bb6384` | `49b5d96e…2a2678` | `aeaff581…7232fc` | `e698e774…6e3584` |
| Vocabulary | 50,000 | 50,000 | 45,000 | 50,000 |
| Training word tokens | 3.41M | 6.32M | 6.19M | 3.64M |
| Bigrams / trigrams / 4-grams kept | 331k / 159k / 47k | 303k / 135k / 55k | 332k / 110k / 39k | 345k / 148k / 39k |
| Vocabulary sections (fixed cost) | 3.22 MB | 3.26 MB | 3.45 MB | 3.25 MB |

Full build statistics (sources, line counts, corpus hash, pruning threshold) are in
`tools/langeval/<lang>.build-report.json`; bilingual and accent statistics in `tools/langeval/<lang>.extras-report.json`.

## Evaluation (language model alone)

`tools/eval_language_model.py` scores a kbdict on a held-out set with no keyboard and no neural model. Each language
has a **dev** set (350 sentences: 250 Tatoeba + 100 MASSIVE "dev" utterances), used for every build choice below, and
a **test** set (550: 400 Tatoeba + 150 MASSIVE "test" utterances), reported only. Neither is ever trained on (see
"Held-out sets").

- **Perplexity** over in-vocabulary words; an OOV word resets the history (as the English build's dev perplexity).
- **OOV**: share of word tokens with no vocabulary entry.
- **Next-word top-3**: at every in-vocabulary word, is it among the 3 most likely non-offensive words given up to 3
  previous words (from `<s>`)? "After the first word" leaves out sentence starts.
- **Accents**: every word whose ASCII fold is shared or differs ("está" → "esta") is typed folded and the model picks
  among the words with that fold; LM = with context, unigram = context-free frequency.

| Test set | es | fr | de | pt |
|---|---|---|---|---|
| Word tokens | 3,867 | 4,161 | 3,941 | 3,894 |
| OOV | 2.59% | 1.42% | 3.50% | 1.41% |
| Perplexity | 184.0 | 134.4 | 282.5 | 197.7 |
| Next-word top-1 | 17.47% | 19.80% | 14.78% | 17.32% |
| Next-word top-3 | 30.66% | 33.08% | 25.45% | 29.85% |
| Top-3 after the first word | 33.54% | 34.38% | 26.03% | 32.25% |
| Accent restoration, LM (unigram) | 93.94% (89.30%) over 1,337 | 96.74% (91.27%) over 1,318 | 94.08% (85.55%) over 422 | 96.60% (86.79%) over 1,560 |
| … ambiguous folds only, LM (unigram) | 92.42% (86.62%) over 1,069 | 95.76% (88.67%) over 1,015 | 88.69% (72.40%) over 221 | 95.47% (82.39%) over 1,170 |

| Dev set | es | fr | de | pt |
|---|---|---|---|---|
| OOV | 2.64% | 1.62% | 3.82% | 1.50% |
| Perplexity | 204.2 | 134.5 | 315.2 | 207.6 |
| Next-word top-3 | 30.26% | 34.34% | 24.27% | 28.76% |

For scale, English (15 MB, 4× the n-grams) has dev400 perplexity 151.5 and an LM-only top-3 of about a third; these
sets are different text, so compare languages with care. German is the weakest: compounds make it the most OOV-prone,
and its cased display forms and long words cost the most vocabulary bytes, leaving the fewest n-grams.

Reproduce: `uv run --no-project --with numpy python -I tools/eval_language_model.py --lang es
AereKeyboard/Resources/es_ES.kbdict tools/langeval/es.test.tsv` (add `--json`).

### What the size budget costs (dev set)

| Change | es | fr | de | pt |
|---|---|---|---|---|
| Shipped budget (kbdict) | 5.70 MB: ppl 204.2, top-3 30.26% | 5.52 MB: 134.5, 34.34% | 5.50 MB: 315.2, 24.27% | 5.68 MB: 207.6, 28.76% |
| kbdict at 6.0 MB | 199.2, 30.55% | 128.8, 34.61% | 315.5 (50k words), 24.07% | 204.4, 29.10% |
| 7.0 MB instead of 6.0, without OASST2 (es) | 192.2, 30.25% vs 199.1, 30.50% | | | |

Spanish vocabulary at 6 MB without OASST2: 40k words 2.80% OOV / top-3 30.64%, 50k 2.60% / 30.50%. With all of OASST2:
40k 2.72% / 29.67%, 50k 2.36% / 29.27%, 60k 2.08% / 28.78% (more words cost n-grams).
German at 5.5 MB: 40k 4.07% / 24.03%, **45k 3.82% / 24.27%**, 50k 3.74% / 23.64%. 50k elsewhere, 45k for German.

### Sources tried (Spanish, dev, 6 MB)

| Sources | OOV | Perplexity | Top-3 |
|---|---|---|---|
| Tatoeba only | 2.96% | 257.1 | 28.22% |
| + Common Voice + MASSIVE | 2.60% | 199.1 | 30.50% |
| + OASST2, all messages (assistant answers too) | 2.36% | 222.2 | 29.27% |
| **+ OASST2, user ("prompter") messages only** (shipped) | 2.60% | 199.3 | 30.62% |

OASST2's assistant answers are long, formal and list-like, the FineWeb lesson again (a big corpus in another
register swamps the conversational one). Its user messages are chat-like, so only they are used.

## Bilingual sanity check (each with English)

For per-word language detection (W5b). "Top N in English" is the share of the language's N most frequent words that
are also English vocabulary words; the token measures are over the language's test set. "Ambiguous" = in both
vocabularies with context-free frequencies within 2 nats of each other.

| | es | fr | de | pt |
|---|---|---|---|---|
| Top 100 words also English words | 26% | 20% | 15% | 17% |
| Top 1,000 | 13.5% | 23.2% | 11.4% | 11.2% |
| English top 1,000 also in the language | 11.0% | 25.8% | 26.8% | 25.3% |
| Test tokens that are also English words | 21.5% | 19.5% | 17.3% | 17.7% |
| … ignoring accents | 22.7% | 23.3% | 18.4% | 19.3% |
| Test tokens truly ambiguous (within 2 nats) | 10.3% | 7.4% | 7.8% | 11.3% |
| Most frequent ambiguous words | a, no, los, me, favor, son, soy, era | ma, plus, son, chose, train, comment, ta, chat, car | in, an, war, hat, bin, so, am, will, man, tag | a, eu, do, me, as, no, favor, email, era |
| Homographs listed | 1,727 | 5,358 | 3,391 | 3,327 |

So about one word in five of real text is also an English word, and one in ten is genuinely ambiguous without
context: detection must use the neighbouring words. The vocabularies also contain the commonest English words ("the",
"of", "and", "you") at low frequency (ln P −10 to −12 against English −5), because the AOSP lists and chat text
contain English; the homograph file gives both frequencies, so a word like "the" still points firmly to English.

## Formats

### kbdict with Unicode keys

The file layout is exactly `tools/build_language_model.py`'s (format v2, 28 sections). Differences:
- **Header byte 44** (`keyFlags`, reserved and 0 in `en_US.kbdict`): bit 0 = keys are UTF-8. The Swift loader reads it
  as `LanguageModel.keysAreUnicode`; the English file has 0 and behaves exactly as before.
- **Keys**: UTF-8, NFC, lowercase (`str.lower`, which matches Swift `lowercased()` here), `’` folded to `'`. Letters
  are a–z plus `àáâãäåæçèéêëìíîïñòóôõöøùúûüýÿßœ`. Internal hyphens are allowed ("peut-être", "e-mail", "a-t-il")
  and French elided clitics end in an apostrophe ("l'", "d'", "j'", "qu'", "jusqu'"). Up to 30 characters.
- **Lookups**: use the instance `lm.lookupKey(for:)` / `lm.wordID(_:)` (case- and NFC-insensitive). The static
  `LanguageModel.key(for:)` is still ASCII-only (English); the engine's calls to it need to move to the instance
  method for these languages.
- **Trie**: over the keys' UTF-8 bytes, so an accented letter is two levels (the first has no word). Children are
  sorted by byte: `'` `-` a–z, then the multi-byte lead bytes.
- **Swipe buckets**: (first, last) letter folded to a–z (é → e, ç → c, ß → s, œ → o); the length is the number of
  letters (characters other than `'` and `-`). `forEachCandidate` folds its arguments for these models.
- **Display forms** keep case and accents: German nouns ("Haus", "Mädchen"), names ("España", "Brasil"), brands.
  The form is the most frequent one inside sentences in the training text, so German "sie" stays lower case while
  "Sie" is a different reading the engine has to capitalise from context. Chat words keep lower case ("mdr", "vc").
- **Loading**: `LanguageModel.bundled(resourceName: "es_ES")` (uncached; the engine owns caching) and
  `LanguageModel.resourceName(for: .spanish)`.

### Tokenisation (what the engine should mirror)

`tools/langdata_common.py` (`tokens`, `split_surface`):
- **French elision**: a word starting `l' d' j' m' n' s' t' c' ç' qu' jusqu' lorsqu' puisqu' quoiqu'` is two tokens:
  the clitic with its apostrophe, then the rest ("qu'est-ce" → "qu'" "est-ce"; "c'est" → "c'" "est"). The model
  then predicts "est" after "c'" and "ai", "aime" after "j'". Kept whole: aujourd'hui, quelqu'un(e)(s), presqu'île,
  prud'homme, entr'acte, c'est-à-dire, **d'accord** (one lexical item in chat), grand'mère, chef-d'œuvre,
  main-d'œuvre, hors-d'œuvre, rock'n'roll. AOSP's French list has ~27,000 pre-elided entries ("l'homme",
  "d'autres"); they are dropped in favour of this split, which keeps the vocabulary for real words.
  *Engine note:* the user types "c'est" as one stretch without a space; look up the part after the clitic with the
  clitic as its context, and insert no space after a clitic.
- **Hyphens**: a hyphenated token is one word when it is in the vocabulary (frequent ones are: "peut-être",
  "est-ce", "vas-y", "E-Mail", "a-t-il"); otherwise it is split at its hyphens.
- **Other apostrophes** (German "geht's", Portuguese "d'água") are part of the word, as in English.
- **Spanish ¿ ¡** are punctuation; a sentence start after them is still a sentence start.

### Accent map (`<locale>.accents.tsv`)

UTF-8 text. Lines starting `#` are comments. Every other line is
`fold<TAB>key<TAB>key…`: an ASCII fold (diacritics stripped, ß → ss, œ → oe, æ → ae, ø → o) and every vocabulary key
with that fold, most frequent first (by the kbdict's context-free frequency). Only folds reached by at least one key
with diacritics are listed; a plain key with the same fold is included ("esta	está	esta	ésta",
"ano	año	ano", "cafe	café	cafe"). German also lists the ae/oe/ue transliteration ("fuer	für"). Sorted by fold. Keys
are kbdict lookup keys; take frequencies and display forms from the kbdict, and decide between several keys with the
LM in context: on the test sets that gets 93.9–96.7% of accented or ambiguous words right, against 85.6–91.3% for
the most frequent spelling alone.

| | es | fr | de | pt |
|---|---|---|---|---|
| Folds | 10,878 | 15,152 | 14,763 | 10,343 |
| With several keys | 1,172 | 2,035 | 442 | 970 |

The **accent test set** is `tools/langeval/<lang>.accents-test.tsv`: `sentence#<TAB>word index<TAB>typed<TAB>expected`
over the keys of each sentence of `<lang>.test.tsv` (1,337 / 1,318 / 422 / 1,560 items; 508 / 531 / 277 / 605 need an
accent added).

### Homographs (`en_<lang>.homographs.tsv`)

`key<TAB>lnP_en<TAB>lnP_xx`, sorted by key, `#` comments: every key in both vocabularies that is among the 20,000
most frequent words of either language, with each kbdict's context-free ln P (2 decimals). E.g. `no	-7.50	-7.67`
(es), `die	-9.25	-7.00` (de), `the	-4.83	-10.83` (es).

## Sources and licences

The licence rule is the owner's: attribution-only (CC0, CC BY, MIT, Apache-2.0, public domain); no share-alike, NC,
ND, GPL/LGPL/MPL dictionaries, or unclear licences. Each licence below was read from the source's own page on
2026-11-27. All downloads are pinned by sha256 in `tools/fetch_language_data_intl.sh`.

| Source | Version | Licence (where it says so) | Used for |
|---|---|---|---|
| AOSP LatinIME word lists `es`, `fr`, `de`, `pt_BR` `_wordlist.combined.gz` | LatinIME commit `127336e9f29d69607eab55982324b210279ae8c5` (main); sha256 in the fetch script | Apache-2.0 (the repository's NOTICE: "Copyright (c) 2008, The Android Open Source Project … Licensed under the Apache License, Version 2.0") | vocabulary, word frequencies, offensive flags |
| Tatoeba `spa`, `fra`, `deu`, `por` per-language exports | weekly export of 2026-11-21 (`Last-Modified`, the same one `en_US` uses): 443,370 / 731,363 / 787,546 / 446,059 sentences | CC BY 2.0 FR; "A part of our sentences are also available under CC0 1.0" (https://tatoeba.org/en/downloads) | n-grams, eval sets |
| Mozilla Common Voice `server/data/<l>/sentence-collector.txt` (es, fr, de, pt) | `common-voice/common-voice` commit `c64ab6770845318f83ef5d2cbb6d1ce7775357b2` | CC0 1.0: "sentence text in `/server/data` comes directly from user submissions in our Sentence Collector … released under a CC0 public domain Creative Commons license" (repository README). The repository's *code* is MPL-2.0; only the CC0 text is used | n-grams |
| MASSIVE 1.1 (`amazon-massive-dataset-1.1.tar.gz`), es-ES, fr-FR, de-DE, pt-PT, "train" partition | sha256 `4cba5faa…0491577` | CC BY 4.0: "The MASSIVE dataset is licensed under CC BY 4.0, Copyright Amazon.com Inc. or its affiliates" (`NOTICE.md`, github.com/alexa/massive at `f966f218`); derived from SLURP, also CC BY 4.0 | n-grams (assistant requests); dev/test partitions in the eval sets |
| OpenAssistant OASST2 (`2023-11-05_oasst2_ready.messages.jsonl.gz`), user messages in es, fr, de, pt-BR | HF revision `179dd21fc55192153d94adb0e0ce8f69e222bf75` | Apache-2.0 (dataset card `license: apache-2.0`, Hub tag `license:apache-2.0`) | n-grams (chat messages) |
| Hand-written chat supplement (`LANGS[...]["chat"]` in `tools/langdata_common.py`) | | our own | vocabulary ("jaja", "mdr", "kkkk", "vc", "hdl") |

Training text sizes after filtering: Spanish 441,919 Tatoeba + 13,018 Common Voice + 10,659 MASSIVE + 13,278 OASST2
lines; French 721,515 + 94,661 + 10,736 + 2,257; German 785,850 + 39,430 + 11,157 + 4,083; Portuguese 443,741 +
41,118 + 10,832 + 1,428. Only processed, quantised models ship; the eval sets (Tatoeba and MASSIVE sentences, with
their ids) are in the repository under their CC BY licences and credited in `THIRD_PARTY_NOTICES.md`.

**Not used, and why:**
- **Common Voice's other files** (`wiki.*.txt` scraped from Wikipedia, `europarl-*`, the Gutenberg and theatre
  files): Common Voice releases the Wikipedia extracts as CC0, but their origin is CC BY-SA Wikipedia text, which the
  rule excludes; Europarl's own terms are unclear. Only `sentence-collector.txt` is read.
- **Wikipedia, wordfreq, OpenSubtitles, Leipzig**: excluded by the rule (share-alike or unclear licence).
- **Hunspell/LibreOffice dictionaries** (most are GPL/LGPL/MPL): not used. The AOSP lists plus training-text counts
  replace English's SCOWL filter.
- **Google Books Ngram** (CC BY 3.0): not needed; AOSP frequencies calibrated on the training text do the
  context-free frequency, as for English.
- **OASST2 assistant answers**: licence fine, but they made the model worse (above).
- **A Brazilian assistant/dialogue corpus**: MASSIVE has only pt-PT and OASST2's pt-BR share is small (1,428
  sentences), so Portuguese is mostly Tatoeba (which mixes Brazilian and European Portuguese). I found no
  attribution-only Brazilian chat corpus with a verifiable licence.

## How it is built

One command per language rebuilds everything from the downloads (checksums verified first):

```bash
tools/fetch_language_data_intl.sh es   # or fr, de, pt; optional 2nd argument: download directory
```

It downloads into the untracked `tools/.cache/intl/` (one directory per source), then runs:
1. `tools/build_language_model_intl.py --lang es --cache <dir>`: the kbdict and its build report;
2. `tools/build_language_extras.py --lang es`: the accent map, homographs, accent test set and bilingual report;
3. `tools/eval_language_model.py`: the dev and test numbers above.

Builds are deterministic: rebuilding gives byte-identical files (checked for all four). Python needs numpy only (run
through `uv run --no-project --with numpy python -I`).

**Model.** `build_language_model_intl.py` imports the English builder's Kneser-Ney, pruning and quantisation code and
does not change `tools/build_language_model.py`. Same model: interpolated modified Kneser-Ney 4-gram, Stolcke entropy
pruning by bisection to the byte budget, backoff weights recomputed after quantisation (normalisation checked: Σ P
between 0.95 and 1.05 over random contexts), 1/12-nat quantisation, top-8 next words per one-word context. The budget
now counts the vocabulary sections exactly (English estimates them).

**Vocabulary.** No SCOWL exists for these languages, so the AOSP list (190k–236k entries) is ranked by the mean of
its calibrated frequency and the training text's own frequency (an AOSP word never seen in training is ranked 1.5 nats
lower), plus training-text words AOSP lacks (≥ 4 occurrences, hyphenated ≥ 3), plus the chat supplement; the top
50,000 (German 45,000) are kept. AOSP's "hand-added" entries carry a placeholder frequency (Portuguese "é" and "à"
had f = 30, which made "é" rarer than "coração"), so their frequency comes from the training text.

**Word frequency (`unigramQ`)** is calibrated as English's: the AOSP f mapped by a least-squares fit against the
training text's counts (es: lnP = −12.74 + 0.0205 f), blended 3:1 with the word's own count where it has 30+.

**Filtering.** Tatoeba's stock names (Tom, Mary and their translations María/Marie/Maria/Tomás, Boston, the
Kabyle/Berber topics) become context breaks, as in English. Common Voice and OASST2 lines with URLs, code, markdown or
long digit runs are dropped; OASST2 is split into sentences of 2–40 words. MASSIVE is lower-case, so it never votes on
a word's case.

## Held-out sets

`tools/make_language_eval_sets.py` wrote `tools/langeval/<lang>.{dev,test}.tsv` (committed): Tatoeba sentences of 3–20
words without the break names, chosen by sha256 of the language and sentence id, plus MASSIVE utterances from its
dev and test partitions (only "train" is ever trained on). Every training line equal to, or sharing a 5-gram with, any
dev or test sentence is dropped from every source, and the build asserts zero exact and zero 5-gram overlap (es
dropped 1,988 lines, fr 7,484, de 1,777, pt 2,586; French Tatoeba has many near-duplicates). All tuning above used the
dev sets only.

## Tests

`AereKeyboardTests/LanguageDataTests.swift`:
- `testEnglishModelIsUnchanged`: `en_US.kbdict`'s sha256 is the committed one, `keysAreUnicode` is false and
  `lookupKey(for:)` equals the static `key(for:)` there.
- `testEachLanguageModelLoadsWithSaneProbabilities`: each kbdict loads with `LanguageModel.bundled(resourceName:)`;
  Unicode keys; size within budget; display forms ("Haus", "España", "E-Mail", "l'"); case- and NFD-insensitive
  lookup; expected next words ("Dank" after "vielen", "est" after "c'", "ai" after "<s> j'"); likelier-word
  orderings; each context's distribution sums to 1 ± 0.06; UTF-8 completions; folded swipe buckets.
- `testAccentMapsAndHomographs`: the maps parse, contain "esta → está", "cafe → café", "fuer → für",
  "voce → você", and every key they list is in the model; the homograph files parse.

**Run on 2026-11-27** (own simulator, iPhone 17 clone, iOS 27.3; the Mac was shared with ~50 other xcodebuild
processes, load average above 700 at times): `LanguageDataTests` 3/3 pass. Full `AereKeyboardTests`: 826 executed,
809 passed, 16 skipped (their own environment gates), 1 failed: `ScribbleDictationTests.testPartialTextReachesTheNoteWithinAFrame`
(first caption 864 ms against a 40 ms budget), which passed alone (23.8 ms). In the first full run
`ScannedTextTests.testImageAnalyzerReadsARenderedImage` hung (Vision on the simulator; it passed alone in 5.6 s) and
`LanguageModelTests.testDecoderLatency` measured 5.90 ms against 5.0 (4.86 ms alone, and it passed in the second full
run). None of these touch the language data; for English the only code change on the hot path is one Bool test in
`wordID(_:)`.

## Open items for W5b

- Switch the engine's `LanguageModel.key(for:)` calls to `lm.lookupKey(for:)` for these models.
- French clitics: no space after "l'", "j'", "qu'"…; a typed "c'est" is clitic + word.
- The trie's multi-byte letters: an incremental decoder that walks bytes must step over UTF-8 sequences (or map a
  tapped "é" to its two bytes).
- The neural next-word model is English only; these languages are n-gram only.
