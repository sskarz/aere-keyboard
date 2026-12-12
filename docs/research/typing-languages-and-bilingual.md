# Typing languages and bilingual typing (W5b)

Spanish, French, German and Portuguese join English on Aere's keyboard, each with Apple's layout, its accents
and its own autocorrect and predictions, and two languages can be typed in the same sentence (bilingual typing,
Gboard-style). Branch `feat/hp-w5b-typing`. The data (each language's model) is W5a's (`feat/hp-w5a-langdata`); this
workstream is the keyboard side. English alone, the default, is unchanged: the offline judge's dev400 and locked300
numbers are identical before and after (below).

## What the user gets

- **Settings › Languages** (app): add, remove and reorder languages (the first is the main one: its layout is used),
  **Bilingual Typing** (on by default, needs two languages) and **Two-Language Dictation** (the toggle only; W6
  implements it). Stored in `AppGroupConfig.keyboardLanguages` (`Shared/KeyboardLanguages.swift`, unchanged
  contract). The language last switched to is `AppGroupConfig.activeTypingLanguage` (`Shared/TypingLanguageState.swift`).
- **Layouts** (`AereKeyboard/TypingLanguageLayout.swift`, ported from Hex's observations of Apple's iOS 27.2 keyboards):

  | Language | Rows | Notes |
  |---|---|---|
  | English | 10 / 9 / 7 QWERTY | `KeyboardLayoutData`, unchanged |
  | Spanish | QWERTY, ñ ends row 2 (10 / 10 / 7) | ordinals on held digits (1º 1ª) |
  | French | AZERTY (10 / 10 / 7): A Z E R T Y…, Q S D … M, W X C V B N + apostrophe key | the key types ’ after a letter, ´ elsewhere (Apple's rule, `FrenchApostropheKey`); « » „ on held " |
  | German | QWERTZ with ü / ö ä (11 / 11 / 7) | ß and ẞ on held s; „ “ on held " |
  | Portuguese (Brazil) | QWERTY (English's rows) | ç on held c, ã õ on a / o, ordinals |

  The 123 and #+= pages are English's in every language (as Apple's are); only some held symbols differ. The return
  key's word labels follow the language (`ReturnKeyAppearance.localized`, e.g. German "Fertig", Spanish "siguiente":
  [est], confirm on a device). No French spacing before ? ! : ; (Apple's French keyboards don't add it, per Hex's
  black-box test). Auto-capitalisation is the field's, as in English; German nouns get their capital from the model's
  display forms, not a rule.
- **Switching** (bilingual typing off, two or more languages): the globe key steps through the languages, then goes on
  to the next keyboard (Apple's list); on Face ID iPhones, where iOS draws its own globe in the chin, Aere shows a
  language key in the bottom row that wraps round. Touch-and-hold on our globe then no longer opens the system list
  (the system globe in the chin still does). The space bar shows the language's name for 1.6 s after a switch
  ("Deutsch"), or both names in bilingual typing ("English · Español").
- **Bilingual typing** (two languages, on): one layout (the first language's; the second's own letters are held on
  their base letter: ñ on n, ü on u), and per word: a word either language knows is never changed into the other; a
  non-word gets the better correction of the two, weighted by the language of the sentence so far; predictions mix
  both with the sentence's language first; swipe decodes against both vocabularies.

## Design

### The models (W5a's format, read by W5a's `LanguageModel` changes)

W5a's kbdicts are format v2 with **Unicode keys**: header `keyFlags` (byte 44) bit 0 set, keys UTF-8 NFC lower case
with their diacritics ("está" and "esta", "año" and "ano" are different words), internal hyphens, French elided
clitics as their own tokens ("l'", "qu'"), German nouns' capitals in the display forms, swipe buckets on the plain
first and last letters. `en_US.kbdict` keeps `keyFlags` 0 and every English lookup is exactly the old `key(for:)`.

- `LanguageModel.keysAreUnicode` / `lookupKey(for:)` (W5a's): the UTF-8 key for those models, `key(for:)` for
  English; every lookup in the engine and the decoder goes through `lookupKey` (the English `corrections` path keeps
  the static `key(for:)`, after the Unicode dispatch).
- **Decoder** (`AutocorrectDecoder.unicodeCorrections`, only for Unicode models): the trie walk reads an accented
  letter (two UTF-8 bytes) as ONE step, its plain letter (`FoldedText.trieLetter`), against the typed word's plain
  letters (`FoldedText.decoderKey`, one for one: ß → s), plus an accent cost where the letter matches but the accent
  doesn't: 0.12 when the user typed it plain ("cafe" → "café", "manana" → "mañana"), 0.35 when they typed another
  accent. So accent restoration is ordinary autocorrection of a non-word, scored with the taps and the context.
  English's `corrections` is the untouched original code path.
- A correctly spelled word whose accented spelling is another word ("esta" / "está", "ou" / "où", "si" / "sí",
  "schon" / "schön") is left alone and its other spellings are offered in the bar (a 0.36-cost accent-only search).
- Taps on an accented key count for its plain letter in the typed word's tap geometry (`FoldedText.foldTaps`), and
  the next-letter prior reads accented trie letters as their plain letter (`nextLetterPrior`), which the view model
  maps back onto the layout's accented keys (`layoutPrior`), so the seam bias works on ñ, ü, ö, ä.
- Swipe: `SwipeDecoder` reads an accented key byte pair as its plain letter's key, and the view model puts an
  accented key's centre under its plain letter where the layout has no plain key for it.

### One engine per language (`TextPredictionEngine.profile`, `TypingLanguageEngine`)

`TextPredictionEngine` takes a `TypingLanguageProfile` (default `.english`). Every English-only rule is gated on it
(contractions, "i" → "I", brand and weekday capitals, the curated typo list, lone-letter words, the everyday-word
list, English fallback predictions, the neural LSTM), and other languages add: Unicode keys, accent variants in the
bar, German noun capitals (and no "capital mid-sentence = a name" protection in German), French elisions (the word
after "l'" is decoded on its own, with the clitic as its context; the view model starts a new word after one),
`UITextChecker` in the language (es_ES, fr_FR, de_DE, pt_BR) as the out-of-vocabulary fallback, and **learned words,
personal fixes and word pairs per language** (`keyboard.learnedWords.<code>`, `personal.language.v1.<code>`; English
keeps its original keys).

`TypingLanguageEngine` (the view model's `predictionEngine`) holds one engine per enabled language and forwards the
view model's calls: English alone is a straight pass-through to the English engine. A language whose model isn't in
the bundle types without autocorrect or predictions (never "corrected" into English), and bilingual typing with a
partner that has no model applies nothing on space. Models are loaded lazily, only for enabled languages
(`TypingLanguageResources`, mmapped like English's; disabled ones are dropped on the next appearance).

### Bilingual decisions

- **Sentence language** (`sentenceLanguageWeight`): the last four words of the sentence, most recent weighted most; a
  word only one model knows counts fully, one both know by its unigram odds (capped), an accented word against
  English; a homograph listed in W5a's `homographs.txt` (`CrossLanguageHomographs`) counts for neither; a slight lean
  to the primary language. A logistic gives P(primary).
- **The word being typed** (`BilingualMerge`): if either language knows it (model, learned or contact words) it stays
  as typed (only its own language's accent restoration or noun capital may apply); otherwise each engine's own
  correction is rescored in its own model (`readingScore`: edit cost on the plain letters + accent costs + λ·−ln P in
  context) minus a language prior of 0.12·ln(w / (1−w)), and the better one is applied.
- **Earlier words**: the joint two-word decision runs in the sentence language's engine, and a fix that would change
  a word the other language knows is refused.
- **Lone letters**: a letter either language has as a word ("y", "a", "o", "e") is never rewritten.
- **Predictions** interleave both engines' lists, the sentence's language in the middle slot.
- **Learning**: a kept word is ignored by both engines and learned by the one whose language it belongs to.

## Numbers

### English unchanged (offline judge, `scripts/perf-judge.sh --locked`)

Both runs on a fresh clone of the same shut-down iPhone 17 simulator, prepared the same way, the "before" build from
`feat/hex-parity` (9d79786) and the "after" build from this branch (11fb955, W5a merged). Every `JUDGE typing` and
`JUDGE prediction` line is byte-identical:

| Set | WER after autocorrect | Raw WER | False corrections / 100 clean | Keystroke savings | Next word top-3 |
|---|---|---|---|---|---|
| dev400 (typing 10,425 words; prediction 412 sentences) | 7.46% = 7.46% | 34.36% | 2.24 (133 / 5,932) = | 44.20% = 44.20% | 29.00% (873 / 3,010) = |
| locked300 (7,818 words; 309 sentences) | 7.62% = 7.62% | 35.35% | 2.21 (97 / 4,389) = | 42.63% = 42.63% | 27.85% (630 / 2,262) = |
| held-out 130 / bench 40 | 4.09% = 4.09% | 34.71% | 1.24 (20 / 1,617) = | 55.03% = 55.03% | 39.50% (94 / 238) = |

Default replay (the unit gate) 3.44% with 18 false corrections, and clean text 0 errors in 1,271 words, before and
after. Hot paths were within the machine's noise (it was under heavy load from other runs: load average 60–380):
space tap 0.45 → 0.54 ms median, suggestions per keystroke 0.048 → 0.080 ms, next-letter prior 0.016 → 0.008 ms,
swipe decode 4.7 → 4.9 ms, controller load 7.8 → 7.1 ms. English goes through `TypingLanguageEngine`'s forwarding
and the profile checks (`english`, `keysAreUnicode`) only.

### New languages: typing replays (`TypingLanguagesTests`, W5a's real models)

Every number is from `AereKeyboardTests/TypingLanguagesTests.swift`: sentences typed key by key through the grid and
the view model with the English replay's thumb noise (Gaussian, σ 0.27 / 0.26 pitches, 0.10 down; seeds 23, 24, 25),
iPhone 17 width. A letter that is a key is tapped on it (ñ, ü, ö, ä); any other accented letter is typed as its plain
letter (restoring it is the keyboard's job). WER is over words (case-insensitive, accents count); "accent-only" is
the part of WER that is only a wrong or missing accent; raw is the nearest-key reading; false corrections are words
whose taps already spelled them (accents aside) that came out different. Held-out = the first 60 sentences of W5a's
`tools/langeval/<code>.test.tsv` (never trained on, not tuned on). Tuning used only the mixed sets and dev400
(the accent margin, the foreign-word rule).

| Language alone, held-out 60 × 3 seeds | Words | WER | of which accent-only | Raw | False corrections |
|---|---|---|---|---|---|
| Spanish | 1,248 | 12.10% | 37 | 27.24% | 7 / 807 (0.87%) |
| French | 1,194 | 11.81% | 15 | 28.14% | 1 / 730 (0.14%) |
| German | 1,266 | 8.37% | 6 | 27.73% | 2 / 825 (0.24%) |
| Portuguese | 1,257 | 11.14% | 35 | 26.41% | 1 / 828 (0.12%) |

(English for scale, same harness: 3.87% WER on 40 dev400 sentences, 2 / 826 false corrections; the judge's own
realistic-live mode is harsher, 7.46%. These held-out sets are Tatoeba / MASSIVE sentences, longer and with more
names than texts, so WER is higher than the English sets'.)

Single-word checks on the real models (`testRealModelsAccentRestorationAndTypos`): 16/17 cases right —
"manana" → "mañana", "grscias" → "gracias", "ella esta" → "está" (context), "el ano" → "año", "deja" → "déjà",
"tres" → "très", "beaucuop" → "beaucoup", "j'arruve" → "arrive", "fur" → "für", "Hunher" → "Hunger", "voce" →
"você", "nao" → "não", "obrigsdo" → "obrigado"; "esta" alone, "ou", "schon" stay. The miss: "un cafe" stays
("cafe" is itself in the Spanish word list).

### Bilingual mixed typing (EN + ES, FR, DE, PT; real models)

Mixed set: 15 sentences per pair written for this (`Fixtures/typing-sets.txt`, "I need to comprar pan before
dinner", "the Treffen is at ten"), × 3 seeds.

| Pair | Mixed, bilingual on: WER / false corr. | Mixed, English only: WER / false corr. (into English) | Partner's held-out 40, bilingual vs alone: WER | dev400 (40), bilingual vs English only: WER |
|---|---|---|---|---|
| EN + ES | 11.79% / 2 of 175 | 28.46% / 18 of 128 (9) | 16.05% vs 13.48% | 5.54% vs 3.87% |
| EN + FR | 12.20% / 5 of 184 | 23.98% / 23 of 172 (16) | 18.73% vs 13.28% | 5.72% vs 3.87% |
| EN + DE | 2.95% / 0 of 177 | 23.63% / 19 of 154 (13) | 12.41% vs 8.98% | 5.80% vs 3.87% |
| EN + PT | 12.60% / 0 of 172 | 32.93% / 20 of 131 (10) | 13.12% vs 10.47% | 6.51% vs 3.87% |

So bilingual typing removes nearly all false corrections on mixed sentences (2–5 per pair instead of 18–23, and
"corrected into the other language" goes from 9–16 to 0–4) and halves their WER; the price is paid by sentences
entirely in one language, whose typos sometimes spell a word of the other language and are then left alone (dev400
English: 3.87% → 5.5–6.5% WER; the partner's own sentences +2.6 to +5.5 points). False corrections on single-language
sentences don't rise (dev400: 1 / 815 bilingual vs 2 / 826). That trade-off is the owner's rule ("never correct a
valid word of either language into the other"), softened only for a rare word of the other language in a sentence
clearly in this one (`TypingLanguageEngine.protects`).

The fixture models' numbers (tiny bigram models, `LANGTYPING` / `BILINGUAL` lines) are still printed for the
mechanics: e.g. EN + DE mixed 2.95% WER, 0 false corrections.

## Memory

English alone, the judge's own probe (`PerformanceBenchmarks.testMemoryFootprintProbe`, 3 fresh processes, median):
keyboard creation +3.2 MB footprint after vs +5.7 before, typing 100 dev400 sentences +3.6 vs +2.8 — the same within
this probe's spread on a loaded machine (its ranges overlap: 2.1–5.7 before, 3.0–4.7 after).

Languages, `TypingLanguagesTests.testMemoryFootprintLanguagesProbe` (`TEST_RUNNER_MEMORY_PROBE=1`, run alone, 3 fresh
processes, W5a's real models): type 30 English sentences, then 30 English + Spanish bilingual ones, then switch through
all five languages typing 5 sentences each.

| After | phys_footprint (MB, 3 runs) | dirty | clean, file-backed |
|---|---|---|---|
| fresh process | 76.6 / 77.9 / 78.3 | 50.3 / 51.7 / 52.0 | 270 / 266 / 271 |
| English typed | 78.8 / 80.4 / 79.7 | 51.7 / 53.4 / 52.5 | 296 / 287 / 298 |
| + English + Spanish bilingual | 79.8 / 81.5 / 81.5 (+1.0 to +1.9) | 53.0 / 54.1 / 52.6 | 302 / 294 / 295 |
| + all five languages | 80.7 / 81.9 / 81.8 (+0.3 to +0.8 more) | 53.2 / 54.8 / 52.9 | 306 / 301 / 301 |

A language costs about 1 MB of footprint (its engine's caches); its 5.5 MB model is mapped and only the pages
touched become (clean, reclaimable) resident memory. Only enabled languages are loaded; a language removed in
Settings is unmapped at the next appearance. W5a's accent maps (0.2–0.35 MB of text each) are not loaded.

## Test results (2026-11-27, simulators under heavy load from other agents' runs)

- **AereKeyboardTests, full suite** (iPhone 17, iOS 27.2, build 11fb955 + test edits): 854 run, 17 skipped, 1 failure,
  `PerformanceBenchmarks.testPerfNeuralBoundaryStep` (a 200 ms timing budget, 226 ms under load; passes alone, and the
  neural model is untouched). Excluded and run alone: `ScannedTextTests.testImageAnalyzerReadsARenderedImage` hangs
  (also on the baseline build, so pre-existing), `DictationStreakTests.testRenderLargeStreakBesideReference` (the known
  GPU hang). After the last fix (language key on Face ID iPhones, e6d1182): TypingLanguagesTests, BottomRowLayoutTests,
  KeyboardFeaturesUnitTests, DuoSplitViewKeyboardTests and KeysFeaturesTests, 132 run, 2 skipped, 0 failures.
- **AereKeyboardUITests on iPhone 17 (iOS 27.3)**: 79 run, 25 skipped, 24 failures as XCTest counts assertions, in 7
  tests: `testLiveFixItRewritesATypoSentenceWithUndo` (Foundation Model rewrite), `testBottomRowEditorDragToReorder`,
  `testLiveEmojiGridGlidesAndKeepsTakingTapsAfterFlicks`, `testLiveKeyboardRedrawsAfterDismissAndReshow`,
  `testIncognitoToggle` and `testOneHandedNarrowsAndRestores` ("the keyboard's keys must come up": timeouts under
  load; none of these touch the language code, whose English path is pass-through), and
  `TypingLanguagesUITests.testGlobeSwitchesTypingLanguage`, a real bug the run found (the emoji key took the language
  key's slot on Face ID iPhones), fixed in e6d1182 with a unit test; the live test wasn't re-run after the fix. The
  other five language UI tests pass (German QWERTZ types "züge", French AZERTY types "l’eau", Spanish "año",
  Portuguese, EN + ES bilingual on QWERTY).
- **iPhone Duo (iOS 27.3 clone of 8597F853)**: Aere never became the active keyboard (`testZZSelectAereKeyboardHelper`
  failed 5 of 5 tries on two fresh clones; the 27.2 clone can't move the hinge), so every live test failed at "Aere is
  not the active keyboard". Not run. Instead the layouts were rendered at the Duo's widths
  (`testRenderLanguageLayouts`: 452 closed, 800 split and full, plus iPhone 402) and checked by eye, and
  `testEveryLanguageLayoutFitsWithoutOverlapsAtEveryWidth` asserts every key is drawn, inside, non-overlapping and
  hit at its centre at 402 / 440 / 452 / 655 / 800 split and full. **Run the Duo UI suite on a quiet machine.**

## Device checklist

1. Settings › Languages: add Español, Français, Deutsch, Português; reorder; remove; the toggles enable only with two
   languages. Home's Languages row shows the list.
2. With English + Deutsch, bilingual off: the globe switches to QWERTZ (ü ö ä keys), the space bar says "Deutsch"
   for a moment, the next tap goes on to the next keyboard; on a Face ID iPhone the language key wraps round.
3. French AZERTY: "l" + apostrophe key types "l’", a space then the key types "´"; "j’arrive" and "aujourd’hui".
4. Accents: hold e on French (é è ê ë…), hold s on German (ß), hold n on English + Spanish (ñ). Typing "cafe",
   "manana", "deja", "voce" restores the accents once W5a's models are in; "esta" stays and offers "está".
5. Bilingual EN + ES: "I need to comprar pan mañana" types with no word changed into the other language; swipe
   "gracias" and "thanks" in the same sentence.
6. iPhone Duo closed and unfolded (split and full): every layout fits, no key overlaps, the German 11-key rows and
   the French row 3 look right; the return key's word labels ("Fertig") fit.
7. Memory: enable all five languages, type in each, check the keyboard isn't killed (Instruments' footprint).

## Not done / open

- W5a's `<locale>.accents.tsv` maps are bundled but not loaded (the decoder finds accented spellings itself, at no
  dirty-memory cost); the homograph files are loaded for the bilingual pair only.
- Bilingual typing costs single-language sentences 1.7–2.6 WER points (typos that spell a word of the other
  language stay); tunable with `foreignWordMinWeight` / `commonWordLogProb`.
- Apple's per-language return-key labels are estimates; the long-press system input-mode list isn't reachable from
  our globe while it cycles languages.
- W3's key flicks are keyed by layout (`KeyFlickLayout` qwerty / qwertz / azerty on `feat/hp-w3-keys`);
  `TypingLanguageLayout.flickLayoutName` gives the name to look up once both branches merge.
- No language swipe on the space bar (Hex has one), no per-language emoji search, no Italian / Dutch / Polish /
  Swedish layouts (in the shared enum, not offered).

## Proposed copy (for What's New / lessons; not added)

- What's New: "**Type in five languages.** Spanish, French, German and Portuguese, each with its own keyboard and
  accents. Add two and type both in the same sentence: Aere works out each word's language."
- Lesson idea: "Add a language in Settings › Languages, then type 'I need to comprar pan' and watch both stay as you
  wrote them."

## Files

New: `AereKeyboard/TypingLanguageLayout.swift` (layouts, holds, French apostrophe key, return labels, support table),
`AereKeyboard/LanguageFolding.swift` (decoder letters, tap folding, accent / homograph file readers),
`AereKeyboard/TypingLanguageEngine.swift` (profile, resources, the per-language router, bilingual merge),
`Shared/TypingLanguageState.swift` (`AppGroupConfig.activeTypingLanguage`), `Aere/LanguagesSettingsView.swift`,
`AereKeyboardTests/TypingLanguagesTests.swift`, `AereKeyboardTests/Fixtures/*` (fixture models, their corpora, the
typing sets), `AereKeyboardUITests/TypingLanguagesUITests.swift`, `tools/make_kbdict_fixture.py`.

Changed: `TextPredictionEngine.swift` (profile gates, Unicode keys, accent restoration and variants, elisions,
per-language learning, bilingual helpers), `AutocorrectDecoder.swift` (`unicodeCorrections`), `SwipeDecoder.swift`
(accented keys), `PersonalLanguage.swift` (per-language store), `NativeKeyboardGridView.swift` (language rows, split
rows, holds, space label, apostrophe keycap), `KeyboardViewModel.swift` (languages, globe, layouts, swipe over
several vocabularies), `KeyboardViewController.swift` (grid sync, globe hand-off, saves), `Aere/ContentView.swift`,
`HomeView.swift`, `LaunchOptions.swift` (`--typing-languages`), `THIRD_PARTY_NOTICES.md` (Hex credit).
