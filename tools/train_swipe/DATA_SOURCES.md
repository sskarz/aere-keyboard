# Training data for the swipe network

`AereKeyboard/SwipeNetwork.swift` runs a network trained only on the recordings below. The app ships the learned weights
(numbers about how fingers move over keys) and never a recording or a sentence. The attribution here is repeated in
`THIRD_PARTY_NOTICES.md`, which ships in the app.

| Source | What was used | Licence |
|---|---|---|
| **swipe.futo.org**, collection `swipe-1` (https://huggingface.co/datasets/futo-org/swipe.futo.org, revision `d71bf5fd7f45b3e7c2ed2d76a21b0dbd3b4ba566`), about a million words swiped by volunteers on their own phones | `train.jsonl` for training, `dev.jsonl` for tuning and early stopping, `test.jsonl` only for the final report | MIT, Copyright (c) 2025 FUTO |

**The sentences people were shown are from Wikipedia** (Mozilla Common Voice's wiki files, says the dataset's card), which
the keyboard's text models avoid for its share-alike licence. FUTO collected the swipes and publishes the set, prompts
included, under MIT. No text from it ships, and no text model is trained on it: the network sees only the path and which keys
the word has. What it learns of language is which key tends to follow which.

**Not used:** FUTO's trained models, their outputs and their code. The design takes one idea from their paper, credited in
`model.py` and in the notices: *FUTO Swipe: Layout-Agnostic Neural Swipe Decoding*, Miller and Kostarevas, 2026, arXiv
2606.25247. The collections `swipe-2` to `swipe-5` weren't downloaded.

## What the splits share

Counted over all rows (2026-12-23):

| | train | dev | test |
|---|---|---|---|
| swipes | 939,550 | 54,269 | 49,970 |
| sessions | 10,889 | 692 | 697 |
| sentences | 96,164 | 5,809 | 5,362 |

- **No session is in two splits**, so a test score is about recordings the network never saw. `prepare.py` stops if that
  changes. Sessions aren't people: the rows don't say whether somebody recorded more than one.
- **Some sentences are:** 365 of test's 5,362 (6.8%) and 399 of dev's 5,809 (6.9%) are also in train, counting exact copies.
  `prepare.py` drops those from training, and copies that differ only in case, punctuation or spacing too.
- **27 sentences are in both dev and test**, and stay: the weights are tuned on dev, so for those the tuning has seen the text
  (not the swipes) that test scores.
- **Words:** almost all are shared, as they would be for any text:
  95.9% of the swipes in test are of a word that is somewhere in train.
- **Against the language model:** its training text (`tools/LANGUAGE_DATA_SOURCES.md`) has no Wikipedia, so the prompts
  shouldn't be in it, but the raw text isn't on this machine and this hasn't been checked sentence by sentence.

A row is one word: `id, session, timestamp, word, canvas_width, canvas_height, orientation, sentence, word_idx,
potentially_invalid_sentence, distance, data: [{t, x, y}]`, x and y from 0 to 1 over ten key widths and three rows (now and
then a little outside), t in ms.
