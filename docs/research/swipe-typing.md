# Swipe (glide) typing: Keyfold vs Hex, benchmark, and changes

Users reported that swipe typing "doesn't feel accurate like the iOS keyboard". This note compares our decoder
with Hex's (open source, MIT) and describes the swipe replay benchmark built to measure it. It then covers what
changed and what's left.

## Result in one table

Held-out sentences from `SwipeReplayTests` (3 seeds, 2,436 swipes). Times are from the iPhone Duo simulator
with a Debug (-Onone) build, measured in the test process.

| Decoder | Typical finger top-1 | top-3 | Sloppy finger top-1 | top-3 | Decode p50 | p95 |
|---|---|---|---|---|---|---|
| Before (SHARK2-lite) | 87.48% | 92.00% | 66.67% | 71.35% | 1.69 ms | 12.66 ms |
| **After (Hex-style)** | **95.07%** | **99.18%** | **85.30%** | **93.97%** | 1.71 ms | **5.63 ms** |

- "top-3" means the word is either the one inserted or one of the two alternatives in the suggestion bar.
- Dev sentences, typical finger: 88.39% → 95.12% top-1, 92.38% → 99.02% top-3.
- Fast taps misread as swipes: 0 of 3,000, before and after.
- Swipes the live tap-vs-swipe rule recognises (typical finger, held-out): 99.1% → 99.3%.

## 1. Algorithm comparison

References: "before" is the decoder as it was at the start of this work (`git show :DictationKeyboard/SwipeDecoder.swift`).
"After" is `AereKeyboard/SwipeDecoder.swift` now. Hex paths are relative to `ios/HEXShared/FullKeyboard/`.

| Aspect | Keyfold before | Hex | Keyfold after |
|---|---|---|---|
| Units | Key width for both axes (before:72-79). A row (about 1.2 key widths) counted more than a key. | Key pitch across and row pitch down (`SwipeDecoder.swift:240`, `:393-404`). | Key pitch across, row pitch (`a.y - q.y`) down (after:170-180). |
| Resampling | 64 equidistant points, raw path (before:85-89, 205-233). | Repeated points dropped, 32 points (`:39`, `:433-449`, `:608-628`). | Repeated points dropped, 32 points (after:183-201, 546). |
| Start / end keys | Nearest key plus neighbours within best+0.5 and ≤ 1.2 keys, at most 3 each (before:183-192). **The word is never considered if the finger lands or lifts off a neighbour** (you→toy, see→zee, coming→none). Every start/end key counts the same. | Up to 4 start keys within 1.6 pitches and 8 end keys within 2.1, nearest two always (`:42-45`, `:586-591`). Each is costed by a two-Gaussian mixture (`:54-58`, `:115-120`, `:250-258`). | Same: 4 start keys / 1.6, 7 end keys / 2.1, mixture costs σ 0.3/0.35 with stray σ 0.8/0.9 (after:41-55, 107, 216-221). |
| Candidate generation | LM (first, last) letter index (`LanguageModel.swift:402-417`); length within 1.5 + 0.5·L of the gesture (before:104, 134). | Model words starting with a start key (sorted-list range, `:300-308`). Kept only if they end on an end key, **every key lies within 1.5 pitches of the path**, and ideal/gesture length is in 0.4–1.8 (`:271-299`). | Our (first, last) index for every start × end key pair. Same near-path filter (1.4) and length ratio (after:228-292). |
| Location channel | Mean point-to-point distance, squared, σ 0.5 (before:136-144). It weighed almost nothing next to shape. | Mean squared distance, 30 nats/pitch². DTW with a 10% band for the best 80 (`:61`, `:320-333`, `:671-688`). | Mean squared distance, 20 nats/pitch² in the quick pass. Banded DTW (15%) for the best 48 (after:57, 73, 333-347, 647). |
| Shape channel | Unit-box shape, σ 0.11 (before:146-153). | Unit-box shape, 60 nats (`:62`, `:653-661`). | Same, 60 nats (after:620). |
| Corners / dwell | None. | Turn and pause evidence: an edit distance in which each turn or pause must be explained by a key of the word, and each key the word turns at, or goes straight through without pausing, must show one. Pauses use `UITouch` timestamps (`:79-111`, `:468-574`). | Turn evidence ported (after:400-505). Pause evidence is implemented but needs touch timestamps, which our capture does not pass (see "What's left"). |
| Language model | `contextLogProb` (trigram → bigram → unigram stupid backoff), weight 0.35 (before:28, 142). | -ln P(word \| previous word), bigram with 0.4 backoff, weight 1.0. The quick pass uses the unigram only (`:64`, `:339`, `:347`, `:368-382`). | Rough prefilter uses the unigram. Quick and aligned passes use our trigram/bigram context with weight 1.15 (after:60, 279-305). We keep two words of context, which Hex doesn't. |
| Names / rare words | Nothing. Rare capitalised words won (Kyrgyz, GPU, Chumash). | `nameCost` of 4 nats for a rare word known only capitalised (`SwipeTyping.swift:55-57`, `:224-235`). | `rareCasedCost` of 4 nats when unigram ln P < -10 and the display form is cased (after:61-65, 279-284). "I", "I'm" and "Monday" stay free. |
| Length prior | Implicit (length tolerance only). | None beyond the length ratio. | `letterCost` exists but is 0: ±0.3 per letter didn't help on dev. |
| Double letters / short words | Repeats collapse ("good" = g-o-d); the LM picks good vs god. | Same (`:283`). One-letter words are not read; a slid tap goes in as a tap (`SwipeTyping.swift:185-212`). | Same collapse. A single-key word is only read from a path ≤ 1.5 pitches (after:278). |
| Pruning / speed | Exact top-K bound on location + LM before shape. | Prefilter to 1,500 by nearness + unigram, quick pass, then the aligned pass for 80. | Prefilter to 400 by rough cost (histogram selection, after:365), quick pass, aligned pass for 48. Hot loops on raw buffers (fast even at -Onone). Transient arrays only; nothing is kept between swipes. |
| Alternatives | Top 3: insert #1, bar shows #2 and #3 (`KeyboardViewModel.swift:858-884`). | Decodes 8 and re-ranks (names). The strip shows the next 3 readings with the likeliest in the centre (`FullKeyboardEngine+SwipeTyping.swift:46-53`). | Unchanged (top 3). Top-3 now 99.2%. |
| Swipe vs tap | Displacement > 1 key, then ≥ 0.10 pt/ms within 500 ms. Never a swipe after 500 ms. Threshold rises to 3 keys right after a tap (before:44-59). Swipes under 100 ms commit as taps (`NativeKeyboardGridView.swift:2004-2017`). | Displacement > one pitch, no time or speed limit (`SwipeTyping.swift:69-70`, `:123`). A swipe that comes back to its own key within 1.6 pitches is a tap (`:197-212`). | Same rules, plus: a slow drag is a swipe once it has travelled more than 2 keys (after:138-153). Before, slow, deliberate swipers typed the first letter. |
| Capture | Points only, no timestamps. Pre-recognition points are one per event; coalesced points after (`NativeKeyboardGridView.swift:1828-1830`, `:1894-1913`). | Points and `UITouch.timestamp` (`SwipeTyping.swift:25-33`). Live preview decode every 70 ms (`:241-260`). | Unchanged. |
| Context passed | prev2, prev1, sentence start (`KeyboardViewModel.swift:895-910`). | One previous word (`FullKeyboardEngine+SwipeTyping.swift:39-42`). | Unchanged. |

Hex also reads English contractions and your own words as extra entries with their own costs (`SwipeDecoder.swift:123-211`). Our LM already contains contractions ("can't", "it's"), so we didn't port that part.

## 2. The benchmark (`AereKeyboardTests/SwipeReplayTests.swift`)

The benchmark is the swipe version of `TypingReplayTests`, with the same corpus and split: `TypingReplayCorpus`, first 60 sentences for dev and the rest held out.

- **Words:** every word of two or more letters is swiped. One-letter words are tapped in real use.
- **Geometry:** the real grid (`NativeKeyboardGridView`, 452×220, `letterKeyCenters` and `letterKeyWidth`), as the live keyboard passes them.
- **Context:** the reference sentence so far, through `KeyboardViewModel.swipeContext`, exactly as `handleSwipe` does it.
- **Finger model:** `SwipeReplayTests.Finger` and `synthesize` (line 253). It is a documented assumption, not measured data. Units are key pitches across and row pitches down.
  - **Aiming:** each distinct letter's key centre, missed by N(0, 0.20/0.18). The first and last keys get N(0, 0.28).
  - **Offset:** a per-swipe systematic offset (0.08 rows low ± 0.07).
  - **Corners:** cut with a quadratic curve, 10–45% of the shorter adjacent segment, capped at 0.8 pitch.
  - **Ends:** a lead-in before the first key in 20% of swipes; overshoot of 0.15–0.55 pitch past the last key in 35%.
  - **Speed and sampling:**
    - Speed: 5–11 pitches/s.
    - Timing: Fitts-like per-segment timing with lognormal jitter, and a blend of minimum-jerk and constant speed.
    - Start: a 20–60 ms still touch-down.
    - Sampling: 60 or 120 Hz with ±15% jitter, plus 0.015 pitch of sensor noise.
- **Sloppy finger:** σ 0.30/0.27, ends σ 0.40, larger cuts, more overshoot, 7–14 pitches/s.
- **Seeds:** dev 11/12/13, test 23/24/25.
- **Metrics:** top-1, top-3, top-1 by letter count, decode p50/p95, and the share the live rule recognises as swipes (`recognisedAsSwipe`, line 241).
- **Detection test:** `testFastTapsAreNotReadAsSwipes` (line 136) counts fast taps that the live rule would read as swipes. It uses 3,000 taps of 40–160 ms with realistic drift, 3% hard slips, and 80–430 ms since the last tap.
- **Gate (the same mechanism as the tap replay):** `testSwipeReplayTestSet` and `testSwipeReplaySloppyFinger` run in every `scripts/verify.sh` unit-test pass and fail when:
  - top-1 < 94%;
  - top-3 < 98.5%;
  - sloppy top-1 < 84%;
  - p95 ≥ 40 ms (loose, so a busy host doesn't flake);
  - fewer than 97% of swipes are recognised.
- **Tuning:** `SWIPE_TUNE=1` runs `testTuneSwipeDecoder`, which tries `TuneVariants` on dev sentences with both fingers.
- **Debugging:** `SWIPE_VERBOSE=1` prints dev misses.

**Real recorded swipes.** Hex's replay of real swipes (commit 045f75a, `ios/HEXMobileTests/TypingReplayTests.swift`, `ios/benchmark/typing-replay/`) doesn't vendor any recordings. Its converter reads public datasets that you download yourself:
- FUTO swipe (MIT, about 300 MB per split);
- How We Swipe (Leiva et al., MIT, 70 MB).

Nothing usable is in the repo, and downloading them was outside this task's permissions, so all numbers here are synthetic. Hex's converter outputs a unit-grid JSON (x 0…1 across q…p, rows at 1/6, 1/2, 5/6, times in ms). A real-swipe test for us would read that same format into `replay`'s path/times pair. See "What's left".

## 3. What changed, measured on dev (typical finger top-1 / top-3 unless noted)

1. **Rewrite to the Hex-style pipeline.** Start/end mixture costs, wider start/end key sets, near-path filter, length ratio, pitch units, 32 samples, DTW shortlist, turn evidence, location 30, shape 60, LM 1.0. Dev went 89.4/93.4 → 94.8/98.8 with the first generator, and test 87.8 → 93.6.
2. **Generator fix.** Corner cuts were capped at 0.8 pitch (before, a long segment could swing a corner more than a pitch off its key, so "downstairs" was unreadable for any decoder). Every number in this note uses the capped generator. The baseline was re-measured with it.
3. **Rare capitalised words cost 4 nats:** 94.77 → 94.95.
4. **Corner key cost 2 → 1:** 94.95 → 95.66. The turn evidence is still worth +0.5 over having none.
5. **Location 30 → 20, LM 1.0 → 1.15, DTW band 0.10 → 0.15.** Chosen on the average of the typical and sloppy fingers. Typical: 95.66 → 95.12. Sloppy: 84.04 → 87.23. Real fingers are rarely as neat as "typical", so we accepted the trade.
6. **Speed.**
   - Raw-pointer inner loops took the aligned pass from 4.9 to 0.3 ms per swipe at -Onone.
   - A histogram selection replaced the full sort.
   - Key distances are now measured against at most 64 path points.
   - The rough prefilter uses the unigram, and the context LM runs only for the 400 prefiltered words. Accuracy was unchanged at prefilter 400; at 200, sloppy lost 0.4.
7. **Slow-swipe rule.** A drag past 2 keys is a swipe even after 500 ms. Recognition went 99.1% → 99.6% on dev, still with 0 false swipes from fast taps.

These were tried and gave nothing on dev, so they stay at their defaults:
- 48 samples;
- ±0.3 nats per letter;
- shortlist 24 or 32;
- near radius 1.2 or 1.7;
- 5 or 9 end keys;
- turn thresholds 25° or 50°;
- unexplained-turn cost 3–8;
- evidence σ 0.5.

Accuracy by word length on held-out swipes (typical finger), before → after:

| Letters | 2 | 3 | 4 | 5 | 6 | 7 | ≥ 8 |
|---|---|---|---|---|---|---|---|
| Before | 92.6% | 91.5% | 85.3% | 81.5% | 83.5% | 85.2% | 83.3% |
| After | 97.8% | 97.6% | 94.1% | 88.5% | 94.1% | 93.4% | 95.0% |

Performance budget (`docs/performance.md`):
- Replay decode p95 fell from 12.7 to 5.6 ms (Debug simulator), well under the 16 ms target.
- `testPerfSwipeDecode` (8 long words on exact key-centre paths): p50 2.2 → 4.5 ms, p95 10.6 → 6.6 ms. Its median rose because more start/end keys and more words are scored.
- Memory: only per-swipe arrays (a few thousand entries) and nothing resident. The model is still read in place from the mapped file.

## The setting

Swipe typing can be turned off: Layout › Typing Tools › **Slide to Type** (`AppGroupConfig.slideToTypeEnabled`, on by
default). The keyboard re-reads it each time it appears. Off, or in a password, code or card field, the grid never starts
a swipe: there is no trail and no decode, and a slide is a tap that moved. It types the letter the finger came down on,
or nothing once the finger is more than 48 pt outside that key. Key flicks, sliding off shift or 123 onto a key, and
Slide to Delete Words don't depend on it. The "Slide to type" lesson shows only while it is on.

## The split keyboard (unfolded iPhone Duo)

The split keyboard draws G and V in both halves and leaves a gap of about three to four keys between them. Until
2026-12-24 the decoder got one centre per letter (the right half's) and the raw path, so a swipe over the left G or V was
measured against the wrong key, and every word whose path crossed the gap was too long for its own template.

`SwipePlane` (`AereKeyboard/SwipePlane.swift`) now turns the path, its times and the key centres into the same swipe over
a one-piece keyboard before the decoder sees them:

- **The map** comes from the key centres, so it holds for QWERTY, AZERTY, QWERTZ and Spanish. The right half slides left
  as one piece until the copies of a letter coincide or, without copies, the inner keys of the tightest row are one
  pitch apart. For English that gives plain QWERTY exactly.
- **In the gap** x runs evenly between the two inner keys, and time shrinks with the distance, so that crossing it isn't
  read as a pause.
- **A slanted stroke** across the gap is kept straight. Without that, only its width would shrink, and the steeper piece
  in the middle would look like two corners.
- **One-piece keyboards** are detected (no wide step in every row) and passed through untouched, bit for bit
  (`testOnePieceKeyboardsAreLeftAlone`).

`testSwipeReplayOnEveryLayout` replays the held-out sentences on nine layouts (`KeyboardTestLayout.all`): two iPhones
upright and one sideways, the closed Duo both ways, and the unfolded Duo at 655 and 801 pt, full and split. All are held to the closed Duo's budgets. The synthetic
finger aims at the nearer copy of a letter drawn twice. How people really cross the gap isn't in any dataset we know of.

## The swipe network

*Trained, tuned and bundled 2026-12-24 (`Swipe.kbswipe`). Not yet timed or tried on an iPhone.*

**Why.** On 5,000 swipes by real people the geometric decoder got 85.96% right at first, Hex 90.84%
(`docs/benchmarks/2026-12-13-typing-on-real-input.md`). Its costs were tuned on our own synthetic finger, and real thumbs cut
corners and overshoot in ways it doesn't model. A small network can learn them from recordings.

**What it does.** `SwipeNetwork` (`AereKeyboard/SwipeNetwork.swift`, trained by `tools/train_swipe/`) sees 64 points of the path
(where, which way, how sharp the turn, how slow, how far along) and answers 32 times along it how likely the finger is aiming
at each key, or at none. A word costs -ln P(its keys | path), summed over every way to spread its keys over the 32 steps (CTC).

- **No keyboard is built in.** Each step draws a smooth pattern over the plane around the finger, and a key's score is the
  pattern at the key's centre. Path and keys are in key pitches and row pitches, after `SwipePlane` has closed a split. Training
  bends path and keys together (stretch, turn, shift, rows sliding against each other, mirroring), so that it learns the finger
  and not QWERTY. How far that carries is unmeasured.
- **Only where the letters are English's, for now** (`SwipeNetwork.knows`): English and Portuguese, and any bilingual pair on
  that layout. French, German and Spanish have their rows elsewhere, which training almost never shows it, and keep today's
  geometry until the network is measured on them. In bilingual typing it reads a swipe once and both decoders get that reading,
  or neither does.
- **0.57 million weights:** 1.14 MB as 16-bit floats, about 2.3 MB in memory, run with Accelerate on the decoder's own queue.
- **Memory** follows `NeuralPredictor`'s rules: it loads after the keyboard appears and only with 40 MB free, never while
  dictating, and goes at a memory warning. Nor does it load with Slide to Type off, or when no typing language has English's
  letter layout.

**In the decoder.** The candidate search is the same, with wider limits (`Parameters.withNetwork`). A candidate costs the
network's cost, plus our language model's with two words of context, plus a small share of today's geometry. Without the network
the decoder is meant to run as before, to the bit, on QWERTY and QWERTZ (`swipe-golden.json` holds words and scores recorded
from the decoder before it). Two exceptions, where key and row pitch are now measured from neighbouring keys
(`SwipePlane.pitches`): AZERTY, whose q, w and a are in other rows, and the landscape iPhone at key height S, whose rows are
36 pt apart, just under half a key (36.1), and used to be taken for a whole key apart.

**What holds the two sides together.** `export.py` writes made-up swipes with the features, probabilities and word costs
computed in Python, and `SwipeNetworkTests` checks that Swift gets the same.

**Budgets:** decode p95 under 16 ms in Release on an iPhone (not measured there yet; 1.4 ms optimised on an M5 Pro Mac), under
5 MB more memory, the file under 1.5 MB (1.14), and at least 99.5% of the words in the dictionary among the candidates (99.54% on
test).

**Against Apple's keyboard.** `SwipeComparisonUITests` plays whole recorded sentences, with their real curves and timing, through
Apple's keyboard and ours on the same device, and `score_replay.py` compares them with confidence intervals. XCUITest can only
draw straight lines, so the test calls the private event classes beneath it (UI test target only).

- **Speed:** points go out 33 ms apart. Closer ones took two display frames each, which played the swipes at half speed until
  2026-12-24. Before a run, Aere's touch trace must show the proof swipes arriving as recorded, within 5% or 20 ms, on the
  iPhone and on the Duo closed and unfolded.
- **Aim:** a recording is laid over the keys as they are drawn. The key frames XCUITest gives are touch areas, whose middles can
  lie lower and further right than the keys, by a different amount for each keyboard and layout. `drawnKeyOffset` holds the
  distance, measured in screenshots, and has to be measured again when a layout or iOS changes. It covers the one-piece keyboard,
  not the split one.
- **Same for both:** the same sentences, in turns, on one hidden simulator at a time. One-letter words are tapped and don't count
  as swipes. A sentence that didn't play at its recorded speed is played again, at most twice.

Results of these runs are kept outside this repository.

**The data's limits.** Everyone in the recordings swiped English on a one-piece QWERTY phone keyboard. The unfolded Duo is tested
with the same paths laid over its size, and with our synthetic finger. French, German, Spanish and Portuguese have only the
synthetic finger and today's decoder (`testSwipeReplayInOtherLanguages`). Results are reported
on 5,000 swipes drawn from the test split with our own seed and no word list (`make_replay.py slice`), over all of them and over
those whose word is in our dictionary. That is a different test from the December report's, so the numbers can't be compared.

**Training and tuning.** 881,837 swipes of 10,889 sessions, 30 epochs in 42 minutes on the Mac mini's GPU. Sentences that also occur
in dev or test were left out, and no session is in two splits. The epoch and the weights were chosen on all 51,607 dev swipes
(85.5% → 91.1% right at once). One weight isn't dev's choice: rare names cost 2 nats where dev would have 1, because its sentences
are full of names. Then test was scored:

| 5,000 recorded test swipes | right at once | among the first three |
|---|---|---|
| geometry only, all | 85.16% | 90.30% |
| **with the network, all** | **91.04%** | **94.28%** |
| geometry only, the 4,760 whose word is in our dictionary | 89.33% | 94.66% |
| **with the network, the same** | **95.29%** | **98.66%** |

It put 330 swipes right and 36 wrong. The other 240 words aren't in our dictionary, so nearly all
of them are out of reach without more words. A few are only written without their apostrophe ("companys") and can still count
as right, since the test compares letters.

**Speed.** Three thousand candidates go to the network's cost instead of 400. To pay for that, a word is dropped once it is 20 nats
behind the best so far, in the scan and while its network cost adds up, and only the best 200 get the geometry pass. On dev that
changes no percentage and takes p95 from 2.3 to 1.7 ms (optimised, this Mac).

**The synthetic finger does a little worse with the network** (812 swipes each, right at once, typical / sloppy finger): one-piece
layouts 98.52% / 91.13% → 97.66% / 90.15%, split upright 98.28% / 90.15% → 98.40% / 92.00%, split sideways 96.80% / 91.38% → 97.41% /
90.76%. Its misses start or end about half a key off ("kids" as "kiss"), which the network weighs as people's swipes do and this
finger's don't. We tune on people.

**The taller upright split** (`split-typing.md`, after this was measured): 98.52% / 90.76% there, from 98.40% / 92.00% at the old key
size. The other eight layouts read exactly as before. Same 812 swipes, run on Linux, which gives the table's numbers for the rest.

**Before the network** (2026-12-23, geometry only).
The four one-piece layouts (iPhone, Duo closed, Duo unfolded upright and sideways) give the same count of right words. With the
synthetic finger and touch times (812 swipes each, right at once, typical / sloppy finger): one-piece layouts 98.52% / 91.13%,
split upright 98.28% / 90.15%, split sideways 96.80% / 91.38%. On an iPhone, typical finger, their own sentences: French 96.81%,
German 96.37%, Spanish 98.86%, Portuguese 98.41%.

**Words we don't have.** On the dev split (51,607 swipes) 5.0% are of a word that isn't in our dictionary. 0.3 points of that are
words we do have, written without their apostrophe in the prompts ("companys"). Of the other 2,406, about 60% are names or other
capitalised words, 9% have a hyphen, 6% are two words we have written as one, 3% are endings or prefixes on a word we have, and
22% are anything else, mostly rare words and, at the start of a sentence, names that can't be told from their capital. Nearly all
are seen once.

**The split keyboard, sideways.** With three seeds (2,436 swipes) geometry alone reads 97.33% there against 98.77% on the full
keyboard. 50 of the 65 misses are swipes across the gap, and the right word is mostly second or third ("there" as "the", "traffic"
as "tragic"). Touch times help there too (96.76% without them). Part of it is the finger: it cuts corners by the length of the
stroke, and strokes across the gap are longer. With the network the two are about even: 97.58% split, 97.78% full
(`testSplitSwipesInDetail`).

## Names and your own words

The dictionary lacks most names (even Amy, Keith and Tim), and it can't grow: the neural model's vocabulary maps to it. So the
decoder searches a second, small table the same way (`SwipeWords.swift`), with a fixed cost for each word in place of the language
model's. Without one, it reads exactly as before.

- **The person's own words**, in every typing language: contacts' names (the supplementary lexicon iOS gives every keyboard, no
  permission asked), My Words and learned words. The contacts list is kept in memory, never stored or logged; what the person
  swipes is learned from as if tapped (word pairs), except in Incognito and private fields. A word the dictionary has is left to it,
  but a name it has comes out as the person writes it and doesn't pay the rare-name cost. Text Replacement shortcuts are left out.
- **20,000 common names** (`names.kbnames`, 179 KB, mapped; `tools/build_swipe_names.py`), English only: 2020 Census first and last
  names, and Natural Earth's cities and countries. Rarer names cost more.
- **After the swipe** a name no dictionary has is left alone by the next key, by later words and by the bar. The keyboard remembers
  the last 32 of them, in memory only.
- **Two languages:** the person's words go with the sentence's likelier language, once.

Tuned on dev with the network (51,607 swipes; the 2,574 of words the dictionary lacks, of any kind, and the 49,033 of words it has):

| | All right at once | Words it has | Missing words won | Dictionary words lost |
|---|---|---|---|---|
| Before | 91.14% | 95.64% | | |
| 5,000 names | 91.42% | 95.62% | 150 | 9 |
| 10,000 names | 91.49% | 95.61% | 192 | 14 |
| **20,000 names (shipped)** | 91.60% | 95.60% | 253 | 18 |
| 40,000 names | 91.72% | 95.59% | 321 | 23 |
| 20,000 names and 1,726 "contacts" | 94.18% | 95.54% | 1,613 | 49 |

- The "contacts" are dev's own missing capitalised words: what a full address book of just the right names could do, and a hard test
  of what so many do to ordinary words.
- 40,000 names took 15 to 23% more time per swipe, 20,000 take 7 to 12% (median, this Mac), so 20,000. The dev text is
  Wikipedia's, with far rarer names than messages have.
- Costs: 12 for the person's own words (dev's best total is at 10, but its text is full of names, so fewer lost words counted for
  more), 13 and up for the bundled ones. Without the network 14 and 15: geometry tells words apart less well.
- A bonus for the person's names that the dictionary has ("Paul") won names but lost common words ("took", "high"), so there is none.
- The words lost on dev are nearly all other names ("Schwartz" as "Schwarz").

**Test slice, once** (5,000 swipes, 20,000 names, no contacts): 91.04% → 91.42% of all, 95.29% → 95.27% of the words the dictionary
has (one word), 20 of the 240 others won.

A name with the path of a common word stays second: "Amy" swiped types "any", with Amy in the bar.

`scripts/check-contact-names.sh` adds made-up contacts to a simulator and prints what the lexicon and the bar make of them. iOS (27.3
simulator) hands contacts over word by word, first and last names, nicknames and companies, with their capitals and accents. A double name
comes apart: a contact's Anne-Marie arrives as Anne and Marie, so swiped in one go it is the dictionary's Annemarie. In My Words it stays whole.

## 4. What's left

- **Touch timestamps: shipped.** The grid hands on each point's time (`onTimedSwipeCompleted`), and both the network and the geometry's pause evidence use them. With the synthetic finger and geometry alone they added 0.9 points (typical, 95.66 → 96.54) and 2.2 (sloppy, 84.04 → 86.26) on dev, which is optimistic: that finger slows into keys by construction.
- **Real swipes:** see "The swipe network".
- **Adjacent-key two-letter words** ("we", "as", "re") need more than one key of travel to count as a swipe. Unless the finger overshoots, they stay taps. Hex has the same threshold.
- **Strip and UX parity with Hex.** Several Hex behaviours are absent:
  - a live preview while swiping (decoded every 70 ms);
  - three alternatives with the likeliest in the centre;
  - a slid tap coming back to its own key typing its letter;
  - a pending space after a swiped word.
- **Device numbers.** All timings here are Debug builds in the simulator. A Release build on a device will be several times faster.
