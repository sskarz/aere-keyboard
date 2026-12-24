# Training the swipe network

The network behind `AereKeyboard/SwipeNetwork.swift`: about 0.57 million weights that read a swipe's path and say, 32 times
along it, how likely the finger is aiming at each key. `SwipeDecoder` scores words with it. What it learned from:
[DATA_SOURCES.md](DATA_SOURCES.md). Why it is built this way, and results: `docs/research/swipe-typing.md`.

Everything big stays in `~/aere-swipe-data`, never in the repository.

```bash
export UV_CACHE_DIR=~/aere-swipe-data/uv-cache
uv venv --python 3.15.3 ~/aere-swipe-data/env
uv pip install --python ~/aere-swipe-data/env/bin/python torch==2.16.0 numpy==2.5.5
alias py='~/aere-swipe-data/env/bin/python -I -B'

py tools/train_swipe/test_train_swipe.py
py tools/train_swipe/prepare.py --data ~/aere-swipe-data/swipe-1 --out ~/aere-swipe-data/prepared
py tools/train_swipe/train.py --data ~/aere-swipe-data/prepared --out ~/aere-swipe-data/runs/first
py tools/train_swipe/export.py --run ~/aere-swipe-data/runs/first \
   --out AereKeyboard/Resources/Swipe.kbswipe --parity AereKeyboardTests/Fixtures/swipe-parity.json
```

| File | What it is |
|---|---|
| `common.py` | The plane, the letters, and the ten input features. `SwipeNetwork.swift` computes the same ones |
| `model.py` | The network and the CTC loss |
| `augment.py` | Bends each training path together with its keys |
| `prepare.py`, `train.py`, `export.py` | The three steps above |
| `make_replay.py` | Recorded swipes as JSON for the bench and the replay tests |
| `bench.sh`, `bench/` | The keyboard's own decoder as a command-line tool: accuracy, time and candidate recall, and tuning with `--try` |
| `score_replay.py` | Scores Aere against Apple's keyboard from what `SwipeComparisonUITests` typed |

## After training

1. **Tune on dev only:** `make_replay.py words --split dev`, then
   `bench.sh dev-words.json --count 6000 --network … --try networkWeight=… --try lmWeight=… --try geometryShare=… --recall`.
   The weights go into `SwipeDecoder.Parameters.withNetwork`.
2. **Report on test once**, with the weights fixed: `make_replay.py slice`, with and without `--network`, on all its swipes and
   on those whose word is in our dictionary.
3. **Budgets:** decode p95 under 16 ms in Release on an iPhone (the bench times this Mac, which says nothing about a phone), under 5 MB more memory, the file under 1.5 MB, and the word among the
   candidates for at least 99.5% of the swipes whose word is in the dictionary.
4. **Bundle it:** `Swipe.kbswipe` goes in the keyboard target and the test target, `swipe-parity.json` in the test target. Until
   the parity file is in the test target `SwipeNetworkTests` skips that test; from then on a missing network fails it. Then delete
   the skip, and check that the keyboard target has the network too: no test can see that.
5. **Against Apple:** `make_replay.py sentences`, `SwipeComparisonUITests` once per keyboard and layout, `score_replay.py`.
   The layouts: iPhone upright and sideways, Duo closed, Duo open upright and sideways, all in one piece (nobody recorded swipes on
   a split keyboard).
