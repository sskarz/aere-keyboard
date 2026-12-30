# Telugu in English letters

Most people type Telugu with English letters ("em chestunnav", "nenu repu vastanu bro") and mix it with English. Aere
types it as one more language, alone or beside English (bilingual typing). The text stays in English letters; nothing
is turned into the Telugu script.

**State (2026-12-29): built, and its unit tests pass.** Numbers marked as the keyboard's code were measured in the
simulator; those marked as simulated come from a Python simulation of the decision rules on the shipped models. What is
still open is in "To measure" below.

## What the person sees

- Languages page: "Telugu", with "In English letters"; Add Language lists "Telugu in English letters". With English and
  Telugu, Two-Language Dictation is off and says "Not available in Telugu".
- The keys are English's, the space bar says "English · Telugu". Nothing else is new.

## The problem: no standard spelling

"vastanu", "vasthanu" and "vasthaanu" are one word, and all are right. So:

- **A sound key** (`TeluguSpelling.soundKey`, twin of `sound_key` in `tools/langdata_te.py`) maps the spellings of a word
  to one key: doubled letters, th/t, dh/d, w/v, ee/i, oo/u, ayi/ai. `telugu-sound-keys.tsv` holds pairs both are tested on.
- **One spelling is never corrected into another.** This also holds for a word one vowel away in sound ("bayaluderava",
  "bayalderava"), with another vowel in its ending ("perigindo?", "perigindi") or a letter doubled ("theeskunnadu"). At
  most the other spelling is offered.
- **The bar shows one spelling of a word**: the person's own once they used it twice (`PersonalLanguage.spellings`), else
  the model's likeliest, in the letters typed so far.
- **Two exceptions.** A word whose letters no one uses for Telugu (over 3.2 nats a letter, four letters or more) is a
  slip, not a spelling: "wathc" sounds like "watch" only by the key. And a missing space is put in: "nenurepu" becomes
  "nenu repu".
- **An ending written on its word stays there**: a known word with ki, ku, lo, ni, nu, tho, la or ga ("officeki") is
  neither split nor cut back to "office".
- "You" forms get their other endings in the same spelling: "chesthunav" offers "chesthunava" and "chesthunaru".

## Words no list has

A list never has every spelling. The other languages keep an unlisted word only when no correction is close; for Telugu
that changes too many right words. A table of letter trigrams (`te_Latn.letters`, 20 KB, mapped) says how Telugu a
word's letters are, and that sets the price of leaving it alone:

    literal = 0.84 + 0.6 × 0.12 × nats(letters)      a correction must beat it by the usual 0.24

English candidates are compared on the same scale after the sentence's language prior. "chesthunnav" is cheap to keep;
"wathc" has letters Telugu doesn't use and is corrected.

The rule was chosen on a simulation of the shipped lists in Python: one slip in a word of dev400 (1,208 slips), and
correctly typed Telugu words that English's list lacks (2,924 of Dakshina, 479 of our dev sentences). **It counts only
English's one-word guesses**, not Telugu's own and not two-word ones:

| Rule | English fixes kept | Telugu changed by English, Dakshina | Telugu changed by English, our dev sentences |
|---|---|---|---|
| English alone | 100% | 19.5% | 40.3% |
| word list only (as the other pairs) | 99.6% (1147/1152) | 6.2% | 2.9% |
| **with the letter table (chosen)** | **98.8%** (1138/1152) | **1.3%** | **0.2%** |

**What a person sees is higher, because Telugu's list guesses too.** Correct Telugu words changed, both languages on:

| Measured with | Our dev sentences | Dakshina |
|---|---|---|
| the keyboard's code (`testSpellingsOfTheDevSentencesStay`), first run | 9 of 480 (1.9%) | not run |
| the same after the doubled-letter, last-vowel and three-letter rules | 5 of 480 (1.0%) | not run |
| simulation, both lists, two-word guesses included, with ayi/ai and the ending rule too | 2 of 479 (0.4%) | 137 of 2,924 (4.7%) |
| the same simulation, English alone | 304 of 479 (63.5%) | 1,131 of 2,924 (38.7%) |

The test allows 1%, a limit set before the first run. The simulation leaves out "favourite", which English changes to
"favorite" by itself. Dakshina is Wikipedia text with many names.

Telugu alone, one-word guesses, same simulation: 181 of 247 slips in our dev sentences are fixed, 11 become a wrong word,
and 1 of 35 unlisted words is changed (Dakshina: 140 of 209, 7, and 40 of 1,428). Keeping right words was preferred.

### What it costs plain English

The keyboard's code, 80 sentences of dev400 typed three times with thumb noise (2,211 words): **4.4% of words end up wrong
with Telugu on, 4.0% with English alone** (first run, before the later rules: 4.8%). Spanish, French, German and Portuguese
cost more on the same English sentences (5.5 to 6.5% against 3.9%, 40 sentences).

Which words, simulated: 17 of 1,151 dev400 fixes are lost, "are" (ade, re), "it's" (t's), "now" (nw), "end" (ens), "night"
(nigth), "I'd" ('d), "say" (aay), "happy" (appy), "thanks" (thaks), "menu" (kenu), "umbrella" (umbella), "stamps" (stams),
"chili" (dhili) and "trivia" (trivi). Of 7,621 fixes of slips in the 3,000 commonest words, at the start of a sentence,
423 are lost (5.6%): mostly a letter left out, doubled or swapped in a short word, which then has Telugu-looking letters:
"very" (veey), "must" (muts), "than" (thna), "its" (ist), "take" (tae), "need" (ned), "point" (pont). They stay as typed;
in about a quarter of them a Telugu word is put instead. Of 28 slips in "the", "and",
"you", "that", "with", "for", "have", "this", "not" and "but" none is lost.
"nigth" was in Telugu's list by our own mistake: English words in `te.chat.txt` without their `_` were spelled as if they
were Telugu. They are marked now, and `tools/langdata_te.py` checks it.

**The rule for common English words** came after that. When a sentence is not clearly Telugu so far (less than 0.65) and
English would correct the word to one of its 3,000 commonest, the word is taken for that slip more easily: leaving it as
typed costs 0.8 more unless its letters look Telugu, a Telugu correction must win by 0.4, and a rare Telugu word (ln P
under -9.5) or a split is only offered. A word in Telugu's list, a likely spelling of an everyday Telugu word ("nen") and
the user's own spellings stay. Simulated, before and after:

| | Before | After |
|---|---|---|
| fixes lost, 3,000 commonest English words at the start of a sentence | 423 of 7,619 (5.6%) | 65 (0.9%) |
| of these, another word put in | 103 | 14 |
| fixes lost in dev400 | 17 of 1,151 | 12 |
| correct Telugu words changed, our dev sentences | 2 of 479 (0.4%) | 4 (0.8%) |
| the same, Dakshina | 137 of 2,924 (4.7%) | 143 (4.9%) |
| slips of Telugu words at the start of a sentence, of 2,707: fixed / made an English word | 2,130 / 16 | 2,118 / 35 |

**Two more rules** came from the words the keyboard's code still lost (24, then 16). Words both lists have ("help", "free")
no longer count as Telugu for the sentence unless they are 3 nats likelier there: "Hey, are you free to help" was 42%
Telugu. And where English would change one of its own words ("vet" to "get", "mich" to "much"), a rare Telugu word of that
spelling no longer stops it while the sentence isn't Telugu. Telugu's own results stayed the same: 3 of 480 correct words
changed, 20.06% wrong words alone (33.74% typed), 9.61% mixed (25.98% typed). Still lost: "are" typed "ade", "me" typed
"e" (everyday Telugu words), "aim" (ain), and slips that also go wrong in English alone.

**English slips that end like Telugu** ("thinga" is "thin" + "ga", "songa" "son" + "ga") were kept as Telugu words with a
case ending. After something English they are now fixed when a common English word is one letter away or two common ones
only lack their space ("feel a"). "officeki" and "movieki" stay whole: cutting an ending off is two letters.

**Words told apart by a doubled letter.** The sound key treats "vadu" (he) and "vaddu" (don't) as one word, so one hid the
other in the bar and in swipes. 18 such pairs are listed in `TeluguSpelling.toldApartByDoubling`, chosen by hand from our
own word list and the word model. It is a list because how common the words are doesn't tell: of the 62 pairs of common
words that differ only in a doubled consonant or in d/dh, most are one word spelled two ways ("ippudu/ipudu",
"undi/undhi", "ledu/ledhu"; 28 of the 29 d/dh pairs), and the bar must not show those twice.

Missing spaces, simulated the same way: of 118 pairs of listed words typed without their space, 88 are split, 85 of them
right. Of Dakshina's 1,409 unlisted words 38 would be split, some of them truly two words ("railwaystation"). Keeping
words with an ending costs 1 of the 1,138 English fixes ("umbella").

## Two languages in one sentence

`TypingLanguageEngine` decides per word, as for the other pairs, with these differences when Telugu is one of the two:
an unlisted word that looks Telugu counts as Telugu for the sentence's language; both languages' readings and the typed
word are compared on one scale; no multi-word fix may touch a Telugu word; "e" and "o" are words, and a lone "i" is only
capitalised in an English sentence. Telugu has no real-word correction, no accents, no homograph table and no iOS spell
checker (its checker would call every word wrong).

✨ Fix asks iOS's English checkers, so it is never offered for a sentence that is mostly Telugu, and in a mixed one
Telugu words don't count. Words common in English are never taken for Telugu here ("meeting" is in both lists): on our
dev sentences all 55 Telugu ones count as mostly Telugu, and 16 of dev400's 412 English ones as partly.

## Loading and memory

Telugu's files are read on a queue 0.35 s after the keyboard starts to appear (`viewWillAppear`, because `viewDidAppear`
can be missing on the Duo) or at the first key, never on the main thread, and only when Telugu is typed now. **Until
they are in, nothing is corrected** (a Telugu word can't be told from an English slip) and nothing is learned;
predictions show, and swipes are read as English if it is on. They are let go when the keyboard hides. At a memory
warning the caches go and the engine stays. The four older languages load as before.

## Dictation

Unchanged. Telugu in English letters is a way of typing that no speech model writes, so dictation reads
`KeyboardLanguageSettings.dictation`, which leaves it out: English + Telugu dictates as English alone (v2, the iPhone's
locale), English + Spanish + Telugu as English + Spanish.

## The word model

`te_Latn.kbdict`: 3,899,906 bytes, 42,000 words, 246k bigrams, 65k trigrams, 9k 4-grams, sha256
`be9e4426b1b8545fc4af0348595e115b1a696bf53018f832d26dc432b03f1115`. `te_Latn.letters`: 19,699 bytes, sha256
`af4d2c303d950192192eb204085826857811fd203b15a6db9b05035ee3674dad`. Rebuild both with
`tools/fetch_language_data_intl.sh te`.

No free corpus of real Telugu chats exists under a licence we accept. The model is made of:

| Source | Lines used | Licence |
|---|---|---|
| Our own sentences (`tools/langdata/te.chat.txt`, 1,000 lines, each written in several spellings by rule) | 205,498 | our own |
| Our own verb forms, generated from a table | 500,000 | our own |
| IndicTalk Telugu (LingoIITGN), friends and family parts (the letter table: all five parts) | 93,819 | CC BY 4.0 |
| MASSIVE 1.1 te-IN, train, put into English letters by our rules | 34,542 | CC BY 4.0 |
| Tatoeba Telugu, the same | 3,180 | CC BY 2.0 FR |

Pins (sha256): IndicTalk revision `b12b46f60b2ef4c146e8f59da0e258e98b192cf0`, `telugu.jsonl`
`180d738e88c536e4f1f7d1ddf8de2a7f5b38f1cd47fca2414b3469352c65c4b0`; MASSIVE 1.1
`4cba5faa11c71437928e17cb1b9b3d8b8e727e7ea363a3a9a8045e19c0491577`; Tatoeba Telugu export
`7cfa1953b97586dd163421501a2a506b8cf620ccc0644d8ebc2608f5b689cd9f`.

Not used in anything shipped: Dakshina (CC BY-SA 4.0; its romanized sentences only measure, outside the repository),
Aksharantar, Telugu-LLM-Labs, tenglish_dataset and UD TECT (share-alike, non-commercial or unclear terms).

729 words that are commoner as slips of English words were left out of the list. A word one slip away from a common
English word stays only if we wrote it or people typed it 60 times in English letters; words put into English letters by
our rules (MASSIVE, Tatoeba) don't count, because "tiket" and "chiken" come from there.

## Test sentences

`telugu-dev.tsv` and `telugu-test.tsv`, 140 sentences each: Telugu, mixed, and English with a Telugu word, in several
spelling styles. A language model wrote them without seeing the training sentences; no Telugu speaker has checked them.
The build drops every training line that equals one or shares five words in a row with one. `telugu-test.tsv` is scored
once, at the end. About 20 everyday training sentences were added after seeing the example sentences of the design
mockup ("10 minutes lo vastanu", "nenu repu office ki…"), so those examples are not a measure of quality.

On telugu-dev the shipped model misses 6.2% of the words, and the next word is among its first three guesses 9.4% of
the time.

## Results

Measured on 30 December 2026 on a Mac mini, on iOS 27.3 simulators. Code: `af9644d`; the loading, memory and play-test
parts ran on the joined build `bceaa5c`, which has it.

**Unseen sentences, scored once** (`testTeluguFinalSentences`, `TEST_RUNNER_TELUGU_FINAL=1`; wrong words of all words):

| | as typed | with the keyboard | correct words changed |
|---|---|---|---|
| Telugu, Telugu alone | 34.18% | 25.37% | 5 of 529 |
| Telugu, English + Telugu | 35.03% | 28.13% | 6 of 495 |
| mixed, English + Telugu | 26.35% | 10.43% | 0 of 1,320 |
| mixed, English alone | 31.12% | 31.79% | 117 of 950 |

Telugu alone gains less than on the development sentences (20.06%). Words the list lacks: 17.5% in the Telugu sentences,
4.1% in the mixed ones, 1.5% in the English ones with a Telugu word, 63.7% in Dakshina's unused part, which is
encyclopedia text. These sentences are used up: tuning on them would make the numbers worthless.

**Against main** (`scripts/perf-judge.sh`): with English alone all 3,314 records are the same; Spanish, French, German
and Portuguese give the same 41 result lines.

**Loading**: with English alone no Telugu file is open in the keyboard's process. With Telugu they open when the
keyboard shows, close when it hides and stay through a memory warning.

**Memory** of the keyboard's process, highest of two rounds each (typing, swiping, emoji, the dictation bar, 25 times
away and back): at rest 58.2 MB with English alone and 57.5 MB with English + Telugu, at peak 58.8 and 61.6 MB. English
alone itself differs by up to 6 MB between the two rounds, and in its second round iOS showed Apple's
keyboard instead of Aere for 18 of the 25 returns; the highest values are from the first.

To measure again: `TeluguTypingTests` with the replays `testTeluguAloneReplay`, `testTeluguMixedReplay` and
`testEnglishSentencesWithTeluguOn`; `testTeluguMemoryProbe` (`TEST_RUNNER_MEMORY_PROBE=1`, alone); the time until Telugu
is in is `TypingLanguageEngine.lastLoad`, printed as `TELUGU-LOAD`.

## Play-test list, for the joined build

Done on 30 December 2026 in simulators, by a UI test on the joined build whose pictures were looked at: all 15 points hold
on an iPhone 18 Pro and on an iPhone Duo closed, unfolded and unfolded with split keys, in light; the main screens also in
dark. Not covered: a real iPhone, a real voice (point 12 used a scripted sentence) and a password field (point 10 used a
one-time code field; iOS brings its own keyboard for passwords). What the keyboard's own tests say about a line is in
brackets.

Seen on the way, and not Telugu's: after switching to another app and back, the iPhone sometimes leaves 16 points of empty
space above the keyboard, with English alone too.

1. Languages page: Telugu is in the Add Language list, adds, and shows beside English. The space bar says
   "English · Telugu", the letter keys stay English's.
2. Type key by key "nenu repu office ki vastanu": nothing is changed. Then "meeting ki late avtundi, sorry", and the same fast.
3. The bar never shows two spellings of one word ("vastanu", "vasthanu").
4. An unusual spelling of your own ("vasthaanu") stays, and is the one offered later.
5. A missing space: "nenu repuvastanu" + space gives "repu vastanu" [telugu-cases.tsv].
6. English slips with Telugu on: "good nigth" gives "night", "this is better thna" gives "than", "veey" gives "very"
   [telugu-cases.tsv]. "ade", "nee", "ani" and "em" stay.
7. Undo a correction with delete or the revert chip: the typed word comes back and is not corrected again.
8. Swipe English and Telugu words, also right after opening the keyboard. Until Telugu is loaded nothing is corrected
   and swipes are read as English.
9. Switch to another app and back, hide and show quickly ten times: no freeze, no empty bar, Telugu still works.
10. A password field and Incognito: type an unusual Telugu spelling several times, leave, and check it isn't offered.
11. Reset learned words: your own spellings are gone.
12. Dictate with English + Telugu on: it works as with English alone.
13. Fix is not offered for a mostly Telugu sentence.
14. Remove Telugu: the space bar label, the bar and corrections are English's again.
15. Telugu alone, without English: "nenurepu" gives "nenu repu", "evening movie wathc" gives "watch" [telugu-cases.tsv].
