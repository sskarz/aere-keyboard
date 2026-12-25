# Split typing on the unfolded iPhone Duo

24 Dec 2026, branch `claude/project-thread-wel3ce` from `main` @ 656bb60. The split keyboard typed about twice as many
wrong words as the full one on the same display. This is where they came from and what changed. Everything here is
simulated typing; nothing has been measured with real thumbs on a real Duo.

## 0. Short answer

| Wrong words, held-out sentences | Split before | Split now | Full |
|---|---|---|---|
| Landscape, `today` thumb, left half / nearest half | 8.43% / 6.91% | **4.87% / 4.54%** | 4.19% |
| Portrait, the same | 9.07% / 7.61% | **3.24% / 2.78%** | 1.76% |
| Landscape, `real-right` thumb | 1.91% | **1.75%** | 1.55% |
| Portrait, `real-right` | 2.52% | **0.99%** | 0.63% |
| Landscape, left thumb 30 pt short of space | 8.23% | **2.66%** | |
| Portrait, the same | 18.09% | **2.94%** | |

The first two rows are `testRealisticLiveEveryLayout`, seeds 23–30 (6,976 words). The others are `SplitTypingBenchmark`,
`set=test`, seeds 23–27 for split (4,360 words), 23–24 for full. The other seven layouts type exactly as before.

## 1. Where the wrong words came from

1. **Spaces that opened the emoji keyboard.** The left half of the space bar starts right beside the emoji key and is a
   third of a whole space bar. A thumb landing short opened emoji and the rest of the sentence was gone: 83 times in 1,040
   sentences, about half of all wrong words.
2. **Portrait used landscape's short rows.** Its rows were 51.8 pt apart where the full portrait keyboard's are 59.8.
   Apple never splits in portrait, so there was no layout of Apple's to match; ours was the landscape one, narrowed.
3. **Smaller ones:** letters lost in the channel between the halves, an "a" that landed on shift, and a vertical spread
   scaled with the rows, as if thumbs were more exact on shorter ones.

## 2. What changed (split only)

| Change | Where | Rule |
|---|---|---|
| Space beside a small key | `splitSpaceBesideKey` | Mid-word, a tap on the inner end of the emoji, globe or 123 key beside a space half is a space. Up to 0.2 of the key's width, times how likely the word is over. |
| Emoji waits a beat | `emojiMayBeSpace`, `emojiWait` | Mid-word, a quick tap on the emoji key beside a space half opens emoji 0.3 s after the lift. If a letter, shift or 123 is hit before that, or while the thumb is still down, it was a space. A second tap on emoji opens it at once; space, delete or return drops it. |
| Into the channel | `splitChannelReach` | Letters and the space halves reach 16 pt past their area (was 4). The middle still types nothing. |
| Shift's top edge | `shiftEdgeBand` | Mid-word, the top 0.12 rows are weighed against the letter above. |
| Vertical spread | `splitTapSpreadY` | 26 pt in both orientations (was 0.38 rows: 19.7 and 22.7 pt). |
| Portrait rows | `KeyboardLayoutMetrics`, `.wideSplit` | The full portrait keyboard's row heights, so the two are equally tall (about 32 pt taller than before), and a 72 pt channel (was 105), so keys are 43.8 pt wide (was 41.3). |

Landscape keeps Apple's split sizes to the point.

**What it costs.** With `real-right`, an emoji tap straight after a word, with no space between, is right 80% of the time
(landscape, was 93%). When it goes wrong it types a space, and the next tap on emoji is back to 93%, since the rule
needs a word in progress. After a space, or in an empty field, emoji is as before. Shift inside a word went from 96% to
91%. Taps in the middle of any key are always that key (`testATapInTheMiddleOfAKeyIsAlwaysThatKey`).

A reach of 0.3 saved little more (landscape, 30 pt short: 2.52% against 2.66%) and took emoji after a word down to 73%.

### Either thumb

It must not matter which thumb types the spaces (owner, 24 Dec 2026). The left one lands beside the emoji key, so it was
the weak one, and after the first round of changes all that was left of the difference was sentences lost to emoji. That
is what the wait is for. Held-out sentences, `real` thumbs:

| Wrong words | Right | Left, 10 pt short | Left, 30 pt short |
|---|---|---|---|
| Landscape, typing always goes on within the wait | 1.75% | 1.74% | 1.79% |
| Landscape, never | 1.75% | 1.99% | 2.66% |
| Portrait, always | 0.99% | 0.96% | 1.06% |
| Portrait, never | 0.99% | 1.19% | 2.94% |

Real typing lies between the two (`SPLIT_TYPES_ON=1` and without it); how often people go on within 0.3 s of lifting the
thumb hasn't been measured here. The tables in §0 are the "never" rows. The price is that emoji opens 0.3 s later when it is
tapped right after a letter; after a space it opens at once.

This is not the timer `autocorrect-before-send.md` rules out: text only ever changes on a key tap.

## 3. Tried and left out

- **Moving the border between emoji and space** to the space bar's side of the gap: it takes emoji taps where no space
  can be meant. The rule above does the same only while a word is in progress.
- **Delete's top edge, like shift's:** as many real deletes lost as letters won.
- **Bigger landscape keys** (pitch 61 for 57): 3.70% against 3.66% with `real-right`, and no longer Apple's sizes.
- **A 56 pt portrait channel:** 0.1 to 0.2 points better, with hardly a gap left between the thumbs.

## 4. How it was measured

Tuned on dev400 sentences (seeds 40–63), then checked on the held-out ones. The runs used the keyboard's real Swift
sources built for Linux, without the neural model and with a stand-in for Apple's spell checker. On `main` it is within 0.1
points of the simulator.

`SplitTypingBenchmark` (its header has the switches) types with several thumbs. `today` is the replay's older one, which
scatters spaces by half a key, 28.5 pt on the split keyboard against about 12 pt in published studies of unsplit phones,
so it makes the space problem look bigger than it is. `real` follows those studies. Nobody has published space taps on a
split keyboard, so how far short a left thumb lands is a guess: hence 10 and 30 pt.

These rules are for a finger coming down. A finger already on 123, ABC or shift that moves is picking a key by sliding, so
`hitTestKeyIndex(sliding:)` leaves them out: otherwise a tap on ABC's inner edge became a space half a point later.

A rule in the hit test must fall through to the letters' own correction when it doesn't apply. A first version returned
early and made landscape worse than before (5.4%); `testUnlikelyLettersAreStillCorrectedOnSplit` now catches that.

## 5. Not checked

A real iPhone Duo; how fast people go on after a space on it; the languages other than English, which share the rules.
