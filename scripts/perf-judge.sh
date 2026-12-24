#!/bin/bash
# The judge: one command that scores a build of Aere's typing, prediction and hot paths offline, the same way every
# time, and prints one summary table. See docs/benchmarks/eval-protocol.md for the sets and the rules.
#
#   scripts/perf-judge.sh <simulator udid> <derivedDataPath> [--locked] [--neural] [--no-build] [--out <dir>]
#
#   --locked    also score the locked300 set (TEST_RUNNER_EVAL_LOCKED=1). For the lead's final judging only, a few
#               times at most; never while tuning.
#   --no-build  reuse the build already in <derivedDataPath> (test-without-building only).
#   --neural    turn on the neural next-word model (NeuralPredictor) for the whole run: TEST_RUNNER_NEURAL=1 for the
#               prediction replay (boundary pass inline), TEST_RUNNER_NEURAL_PREDICTOR=1 for everything else.
#               TEST_RUNNER_NEURAL_WEIGHT=<λ> in the environment overrides the neural/n-gram mix.
#   --out      where records, the log and summary.md go (default <derivedDataPath>/judge/<timestamp>).
#
# Runs (AereKeyboardTests, on your own simulator; it needs a signed simulator build, so the App Group works):
#   - typing replay, realistic live mode: dev400 and the held-out TypingReplayCorpus set, seeds 23-25 each
#     (+ locked300 with --locked);
#   - typing replay, realistic live mode, on every keyboard (iPhones, the closed Duo and the unfolded one, split and
#     full, both ways up): the held-out set, seed 23, one row per layout; and the tap storm (TouchStormTests);
#   - typing replay, default mode: the held-out gate (seeds 23-25) and the clean-text-unchanged check;
#   - prediction replay: the live bench's 40 sentences and dev400 (+ locked300 with --locked);
#   - PerformanceBenchmarks (hot-path medians / p95), and the eval-set overlap checks;
#   - memory: PerformanceBenchmarks/testMemoryFootprintProbe alone, in its own xcodebuild run (a fresh process), 3 times.
# Records are written in the live harness's JSONL schema (typing-*.jsonl, prediction-*.jsonl), so
# benchmarks/analyze.py can read them next to live results.
set -euo pipefail
cd "$(dirname "$0")/.."

UDID="${1:?usage: scripts/perf-judge.sh <udid> <derivedDataPath> [--locked] [--neural] [--no-build] [--out dir]}"
DD="${2:?usage: scripts/perf-judge.sh <udid> <derivedDataPath> [--locked] [--neural] [--no-build] [--out dir]}"
shift 2
LOCKED=0
NEURAL=0
BUILD=1
OUT=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --locked) LOCKED=1 ;;
    --neural) NEURAL=1 ;;
    --no-build) BUILD=0 ;;
    --out) OUT="$2"; shift ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
  shift
done
mkdir -p "$DD"
DD="$(cd "$DD" && pwd)"
OUT="${OUT:-$DD/judge/$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
LOG="$OUT/judge.log"

DEST=(-project Aere.xcodeproj -scheme Aere -destination "id=$UDID" -derivedDataPath "$DD")
if [[ $BUILD == 1 ]]; then
  echo "building for testing (log: $OUT/build.log)"
  xcodebuild build-for-testing "${DEST[@]}" > "$OUT/build.log" 2>&1 || { echo "build FAILED (see $OUT/build.log)"; exit 1; }
fi

TESTS=(
  AereKeyboardTests/EvalCorpusTests
  AereKeyboardTests/TypingReplayTests/testRealisticLiveGridMatchesLiveKeymap
  AereKeyboardTests/TypingReplayTests/testRealisticLiveDev400
  AereKeyboardTests/TypingReplayTests/testRealisticLiveHeldOutSeeds23to25
  AereKeyboardTests/TypingReplayTests/testRealisticLiveEveryLayout
  AereKeyboardTests/TouchStormTests
  AereKeyboardTests/TypingReplayTests/testReplayTestSet
  AereKeyboardTests/TypingReplayTests/testReplayCleanTextIsUnchanged
  AereKeyboardTests/PredictionReplayTests/testPredictionBench40
  AereKeyboardTests/PredictionReplayTests/testPredictionDev400
  AereKeyboardTests/PerformanceBenchmarks
)
if [[ $LOCKED == 1 ]]; then
  TESTS+=(AereKeyboardTests/TypingReplayTests/testRealisticLiveLocked300
          AereKeyboardTests/PredictionReplayTests/testPredictionLocked300)
fi
ONLY=()
for t in "${TESTS[@]}"; do ONLY+=(-only-testing:"$t"); done

echo "running the judge on $UDID (log: $LOG)"
set +e
TEST_RUNNER_EVAL_OUT="$OUT" TEST_RUNNER_EVAL_LOCKED="$LOCKED" TEST_RUNNER_EVAL_RUN="judge" \
  TEST_RUNNER_NEURAL="$NEURAL" TEST_RUNNER_NEURAL_PREDICTOR="$NEURAL" \
  xcodebuild test-without-building "${DEST[@]}" "${ONLY[@]}" > "$LOG" 2>&1
STATUS=$?

# Memory: the footprint probe alone, in its own xcodebuild invocation (a fresh test process each time), 3 runs.
# Inside the long run above, the footprint depends on what ran before it.
MEMLOG="$OUT/memory.log"
: > "$MEMLOG"
for i in 1 2 3; do
  echo "memory probe run $i/3"
  TEST_RUNNER_MEMORY_PROBE=1 xcodebuild test-without-building "${DEST[@]}" \
    -only-testing:AereKeyboardTests/PerformanceBenchmarks/testMemoryFootprintProbe > "$OUT/memory-$i.log" 2>&1 \
    || { echo "memory probe run $i FAILED (see $OUT/memory-$i.log)"; STATUS=1; }
  grep "^MEMPROBE " "$OUT/memory-$i.log" >> "$MEMLOG" || true
done
set -e

python3 - "$LOG" "$OUT" "$LOCKED" "$STATUS" "$MEMLOG" <<'PY'
import re, sys
log, out, locked, status = sys.argv[1], sys.argv[2], sys.argv[3] == "1", int(sys.argv[4])
memlog = sys.argv[5]
text = open(log, errors="replace").read()
probes = [dict((k, float(v)) for k, v in re.findall(r"(\w+)=([-\d.]+)", l)) for l in open(memlog) if l.startswith("MEMPROBE")]

def kv(line):
    return dict(re.findall(r"(\w+)=([^\s|]+)", line))

typing, pred, layouts = {}, {}, []
for line in text.splitlines():
    if line.startswith("JUDGE typing "):
        d = kv(line); typing[d["set"]] = d
    elif line.startswith("JUDGE layout-typing "):
        layouts.append(kv(line))
    elif line.startswith("JUDGE layout-typing-space "):
        d = kv(line); d["layout"] += " (space: nearest half)"; layouts.append(d)
    elif line.startswith("JUDGE prediction "):
        d = kv(line); pred[d["set"]] = d
legacy = re.search(r"TYPING-REPLAY set=test words=(\d+) wer=([\d.]+)% raw=([\d.]+)% falseCorrections=(\d+)", text)
clean = re.search(r"MULTIWORD set=clean words=(\d+) wer=([\d.]+)%.*?falseCorrections=(\d+)/(\d+)", text)
clean_errors = None
if clean:
    clean_errors = round(float(clean.group(2)) * int(clean.group(1)) / 100)
perf = {}
for m in re.finditer(r"^PERF (\S.*?) median=([\d.]+)ms p95=([\d.]+)ms n=(\d+)", text, flags=re.M):
    perf[m.group(1)] = (float(m.group(2)), float(m.group(3)), int(m.group(4)))
mem = re.search(r"PERF memory.keyboardDelta=([\d.]+)MB process=([\d.]+)MB", text)
failures = sorted(set(re.findall(r"Test Case '-\[(\S+ \S+)\]' failed", text)))
skipped = sorted(set(re.findall(r"Test Case '-\[(\S+ \S+)\]' skipped", text)))

def cell(d, k, fmt="{:.2f}"):
    return fmt.format(float(d[k])) if d and k in d else "-"

L = []
L.append("## Aere perf judge" + (" (with locked300)" if locked else ""))
L.append("")
L.append("### Typing (realistic live mode, thumb noise seeds 23-25)")
L.append("")
L.append("| Set | Words | WER after autocorrect, % | Raw-key WER, % | False corrections / 100 clean words | Lost taps | Emoji derails | Returns typed |")
L.append("|---|---|---|---|---|---|---|---|")
for name, label in [("dev400", "dev400 (tune here)"), ("locked300", "locked300 (judging only)"), ("test", "held-out 130 (live bench's set)")]:
    d = typing.get(name)
    if d is None:
        if name == "locked300" and not locked:
            continue
        L.append(f"| {label} | not run | | | | | | |")
        continue
    L.append(f"| {label} | {d['words']} | {cell(d,'wer')} | {cell(d,'raw')} | {cell(d,'fc100')} ({d['fc']}/{d['clean']}) | {d['lost']} | {d['derails']} | {d['returns']} |")
L.append("")
L.append("### Every keyboard (held-out set, seed 23, the same thumb scatter in points; reported, not gated)")
L.append("")
L.append("| Keyboard | Words | WER after autocorrect, % | Raw-key WER, % | False corrections / 100 clean words | Lost taps | Letter tap, ms | Rebuild, ms |")
L.append("|---|---|---|---|---|---|---|---|")
for d in layouts:
    ms = ["{:.3f}".format(perf[k][0]) if k in perf else "-" for k in (f"grid.tapDownUp[{d['layout']}]", f"grid.rebuild[{d['layout']}]")]
    L.append(f"| {d['layout']} | {d['words']} | {cell(d,'wer')} | {cell(d,'raw')} | {cell(d,'fc100')} | {d['lost']} | {ms[0]} | {ms[1]} |")
if not layouts:
    L.append("| not run | | | | | | | |")
L.append("")
L.append("Default replay mode (the unit gate): " + (f"held-out WER {legacy.group(2)}% (raw {legacy.group(3)}%), {legacy.group(4)} false corrections, {legacy.group(1)} words" if legacy else "not run") + ".")
L.append("Clean text typed at key centres: " + (f"{clean_errors} errors in {clean.group(1)} words, {clean.group(3)} false corrections (gate: 0)" if clean else "not run") + ".")
L.append("")
L.append("### Prediction (offline replay of the bench's testPrediction)")
L.append("")
L.append("| Set | Sentences | Keystroke savings, % | Next word in bar after space (top-3), % | Exactly right |")
L.append("|---|---|---|---|---|")
for name, label in [("bench40", "bench 40 (live bench's set)"), ("dev400", "dev400 (tune here)"), ("locked300", "locked300 (judging only)")]:
    d = pred.get(name)
    if d is None:
        if name == "locked300" and not locked:
            continue
        L.append(f"| {label} | not run | | | |")
        continue
    L.append(f"| {label} | {d['sentences']} | {cell(d,'ksr')} | {cell(d,'top3')} ({d['next']}) | {d['exact']}/{d['sentences']} |")
L.append("")
L.append("### Hot paths (PerformanceBenchmarks, simulator ms)")
L.append("")
L.append("| Path | Median | p95 | n |")
L.append("|---|---|---|---|")
KEY = ["viewModel.characterTap", "viewModel.spaceTap(personal 4000, warm)", "viewModel.spaceTap(adjacent typos, warm)",
       "engine.suggestions/keystroke", "engine.suggestions/afterSpace(personal 4000)", "engine.pendingAutocorrect/space",
       "engine.nextLetterPrior+wordEnd/tap", "joint.pairDecision(prefetched)", "grid.tap(learned offsets)",
       "grid.tap(space edge)", "viewModel.withSmartChips/keystroke", "swipe.decode", "controller.loadView+viewDidLoad"]
for k in KEY:
    if k in perf:
        m, p, n = perf[k]
        L.append(f"| {k} | {m:.3f} | {p:.3f} | {n} |")
    else:
        L.append(f"| {k} | - | - | - |")
L.append("")
L.append(f"### Memory (footprint probe alone in a fresh process, {len(probes)} runs: median [min, max] MB)")
L.append("")
if probes:
    def stat(k):
        v = sorted(p[k] for p in probes if k in p)
        if not v:
            return "-"
        med = v[len(v) // 2] if len(v) % 2 else (v[len(v) // 2 - 1] + v[len(v) // 2]) / 2
        return f"{med:.1f} [{v[0]:.1f}, {v[-1]:.1f}]"
    L.append("| When | phys_footprint | dirty (internal) | compressed | clean, file-backed (external) |")
    L.append("|---|---|---|---|---|")
    for p, label in [("start", "fresh process, before the keyboard"), ("created", "right after keyboard creation"),
                     ("typed", "after typing 100 dev400 sentences")]:
        L.append(f"| {label} | {stat(p + '_footprint')} | {stat(p + '_dirty')} | {stat(p + '_compressed')} | {stat(p + '_file')} |")
    for a, b, label in [("start", "created", "keyboard creation"), ("created", "typed", "typing 100 sentences")]:
        d = sorted(p[b + "_footprint"] - p[a + "_footprint"] for p in probes)
        L.append(f"| footprint added by {label} | {d[len(d) // 2]:.1f} [{d[0]:.1f}, {d[-1]:.1f}] | | | |")
else:
    L.append(f"memory probe produced no numbers; see {out}/memory-*.log")
if mem:
    L.append("")
    L.append(f"(In-run `memory.keyboardDelta` {mem.group(1)} MB / process {mem.group(2)} MB is in the log only: it depends on "
             "what ran before it in the long test process.)")
L.append("")
L.append(f"All {len(perf)} PERF lines are in {log}.")
L.append("")
if failures:
    L.append("**FAILED tests:** " + ", ".join(failures))
else:
    L.append("All judge tests passed." if status == 0 else f"xcodebuild exited {status}; see {log}.")
if skipped:
    L.append("Skipped: " + ", ".join(skipped))
L.append(f"Records (benchmarks/analyze.py schema): {out}/*.jsonl")
summary = "\n".join(L) + "\n"
open(f"{out}/summary.md", "w").write(summary)
print(summary)
bad = status != 0 or failures or (clean_errors or 0) > 0
sys.exit(1 if bad else 0)
PY
