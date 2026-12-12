# X2: a model in the web view's WebContent process (WebAssembly)

> **Dropped on 2026-11-27, without a device test.** The owner decided not to pursue it. The code was deleted (it was Debug-only and never in main); this write-up keeps the simulator findings. Paths and branches named below no longer exist.

Date: 2026-11-26. iOS 27.3 simulator (iPhone 17 Pro), Xcode 27.3 beta, Apple-silicon Mac. Experiment X2 from
`capabilities/00-master-list.md`; background in `capabilities/02-webview-and-xpc-workarounds.md` §2.9.

**Question:** can a bigger model run outside the keyboard's memory budget, how fast is it, and what is WebContent's
memory limit under a keyboard host?

**Short answer (simulator):**
- **It works, and it matches.** The keyboard's own next-word model runs in WebAssembly in a hidden web view. On dev400 it gives the same top 3 as Core ML 99.1% of the time, with the same hit rate (34.45% vs 34.45%).
- **It's fast.** One word boundary costs 0.54 ms inside the page, and about 1 ms with the round trip from the keyboard. A 105 MB model costs 6 ms, and a 294 MB one 16 ms.
- **Its memory isn't charged to the keyboard.** A 105 MB model, or 2.5 GB of heap, left the keyboard's footprint where it was.
- **But the second web view costs the keyboard 9–12 MB and a 1.3–1.9 s cold start.**
- **The real limit is on the device.** The simulator has no jetsam. WebKit capped WebAssembly at 2560 MB in all and threw a catchable "Out of memory"; nothing was killed. What iOS does to WebContent under a keyboard on a device still has to be measured; the plan is below (about 15 minutes).

Everything is Debug-only and off by default. Release builds contain none of it.

---

## 1. What was built

| Piece | Where | What it does |
|---|---|---|
| WASM kernel | `tools/wasm_model/x2kernel.c` (11.5 KB `.wasm`) | One step of the LSTMP (int8 weights, per-row scale and zero point; f32 state), log-softmax, top-48. Two matrix-vector kernels: **i16** (input quantised to int16 per call, `i32x4.dot_i16x8_s`) and **f32** (reference). SIMD128, no imports, no libc. Built with `zig cc` from a scratch pip venv (`pip install ziglang`); no system-wide toolchain. |
| Page runtime | `tools/wasm_model/x2model.js`, `page.html` | It reads `NextWord.mlmodelc`'s `model.mil` and `weight.bin` directly, so the WASM model uses the **same int8 bytes** as Core ML. It keeps a per-prefix state cache like `NeuralPredictor.compute`, so each boundary is one step. Also: the synthetic bigger models, the heap stress and the WebGPU probe. |
| Generated page | `AereKeyboard/WasmModelPage.swift` | `tools/wasm_model/build.sh` inlines the JS and the kernel (base64) into one HTML string in `#if DEBUG`. |
| Host and lab | `AereKeyboard/WasmModelLab.swift` (`#if DEBUG`) | `WasmModelHost`: one hidden 1×1 `WKWebView` per keyboard process. It uses an `https://wasm-model.example/` secure context and a non-persistent data store. It is kept across hide/show and re-parented on appearance. Calls go through `callAsyncJavaScript`; termination is recovered by reloading. `WasmModelLab`: the field commands (below). |
| Hooks | `KeyboardViewController` (2 lines, `#if DEBUG`), `AppGroupConfig.wasmModelResultsKey`, `DeveloperView` "Web View Model (X2)" section | — |
| Tests | `AereKeyboardTests/WasmModelTests.swift` (7), `AereKeyboardUITests/WasmModelUITests.swift` (4, plus 2 opt-in helpers) | — |
| Checks | `tools/wasm_model/check_node.mjs` (the kernel against a float64 JS LSTMP), `tools/wasm_model/sim_memory.sh <udid>` (footprints of the keyboard and WebKit processes) | — |

**Weights transport.** iOS 27's `WKUserContentController.addBuffer(_:name:to:)` works from a keyboard. In JS,
`window.webkit.buffers.x2weights` is a `WebKitBuffer` that offers only `asLatin1String()` and `asUTF16String()`, not an
ArrayBuffer. One char per byte, copied into WASM memory:
- 9 MB costs 14–31 ms in the unit tests and 29–96 ms in the keyboard.
- Base64 chunks over `callAsyncJavaScript` take 52 ms (the fallback).
- No code is downloaded: the kernel and JS are in the binary, and the weights come from the bundle (or could come from the App Group).

**How to run it.** In the Aere app, open Developer › Web View Model (X2). Tap a test, then tap the field so Aere comes up. The keyboard
reads a command that ends the text before the cursor, `x2:<command>!`. It deletes the command, runs it, and types one line per
result into the field. With Full Access, the result also goes to the App Group list shown on that page. Commands:
`status`, `load`, `parity`, `big 36|105|164|305`, `stress <stepMB> <maxMB>`, `crash`, `gpu`, `kill` (simulator),
`watch` (a status line after every hide/show), `release`, `all`.

---

## 2. Results (simulator)

### 2.1 Same model, same answers

dev400, every word after the first, built like `eval_next_word.py`. Each prefix is run through `NeuralPredictor.computeNow` (Core ML) and
through the page, in order, so both sides resume from the cached sentence state (`WasmModelTests.testDev400ParityWithNeuralPredictor`):

| | i16 kernel | f32 kernel |
|---|---|---|
| Prefixes | 3010 | 3010 |
| Top-1 same as Core ML | 99.7% | 99.7% |
| Top-3 same set (same order) | 99.1% (98.3%) | 99.1% (98.3%) |
| Mean top-3 overlap | 2.99 / 3 | 2.99 / 3 |
| Hit@3, Core ML vs WASM | 34.45% vs 34.45% | 34.45% vs 34.45% |

- The ~1% that differ are near-ties that Core ML's fp16 arithmetic breaks differently.
- Against a float64 JS reference (`check_node.mjs`), both kernels give the identical top 3 on 30/30 random contexts. The largest log-prob error is 1.6e-5 (f32) or 6.5e-4 (i16).
- The keyboard's own run on its built-in probe sentences (167 prefixes) gives 98.2–98.8% the same top-3 set.

### 2.2 Speed (one word boundary, sentence state cached)

| Path | p50 | p95 |
|---|---|---|
| WASM i16, inside the page (batch of 9030 calls ÷ count) | **0.54 ms** | — |
| WASM f32, inside the page | 0.80 ms | — |
| Keyboard → page → keyboard (`callAsyncJavaScript`, i16) | 0.95–1.06 ms | 1.8–2.3 ms |
| Bare IPC round trip (no-op call) | 0.10–0.18 ms | 0.2–1.9 ms |
| Core ML `NeuralPredictor`, simulator **CPU** | 3.4–3.6 ms | 5.3–6.4 ms |
| Same kernel in Node (V8) on the Mac | 0.52 ms | — |

- WebKit rounds `performance.now()` to 1 ms, so the in-page times come from batch totals.
- On a device, Core ML uses the ANE and will be faster than in the simulator. The WASM number is CPU on both.

### 2.3 Bigger models the keyboard can't hold (synthetic weights, timing and memory only)

These have random int8 weights generated in the page (no download). They have the same architecture as the shipped model, with the sizes scaled up:

| Model | Weights in WASM heap | Build | Per boundary (page) | Round trip p50 / p95 | Keyboard footprint change |
|---|---|---|---|---|---|
| Shipped (V16k E256 H1024 L2) | 10 MB | 5–45 ms (from the buffer) | 0.54 ms | 1.0 / 2.0 ms | +0.0–0.7 MB |
| V32k E512 H2048 L2 | 36 MB | 21 ms | 2.1 ms | 2.3 / 5.5 ms | +0.2 MB |
| V32k E1024 H4096 L2 | 106 MB | 72–90 ms | 6.0–6.2 ms | 6.2–6.4 / 6.7 ms | −1.2 MB |
| V50k E1024 H4096 L3 | 159 MB | 87 ms | 9.2 ms | 9.8 / 25 ms | −0.1 MB |
| V32k E1536 H6144 L3 | 294 MB | 164 ms | 16.4 ms | 17.3 / 26.9 ms | −0.9 MB |

From the Mac (`sim_memory.sh`), with the 105 MB model loaded, the WebContent process was at **202 MB** footprint and the
keyboard at **41 MB**. That's the out-of-process point.

### 2.4 The cost on the keyboard's side

- **Creating the page:** 50–100 ms on the main thread, then **1.3–1.9 s** until the page is ready (one run took 3.3 s). That time is the WebContent launch plus the page; the main thread isn't blocked during it.
- **Keyboard footprint when the page is created: +9 to +12 MB.** That's WebKit's UI-process side for a second web view: the dictation page already exists with Full Access, and the model page uses its own non-persistent data store.
  - The report-02 spike measured +3.6 MB for a first, bare WKWebView.
  - This is about what the in-process `NeuralPredictor` costs (~9.6 MB), so moving *today's* model out of process saves nothing.
  - Only a model bigger than ~10 MB is a net win.

### 2.5 Memory stress (`x2:stress`)

The test grows `WebAssembly.Memory` in 256 MB steps and fills every byte with pseudo-random data, so the pages can't be compressed. Report 02's 1 GB spike touched one byte per page, and those pages compress to almost nothing.
- At **2560 MB in all** (one memory of 2304 MB, then a second one of 256 MB), the next `grow` threw `RangeError: Out of memory`.
- WebContent wasn't killed, the page stayed usable, and the keyboard stayed at 35–41 MB.
- At that point the Mac's `footprint` showed WebContent at **2648 MB**.
- So the simulator's limit is JavaScriptCore's own WebAssembly cap (it's per process, since a second memory didn't help), not jetsam. The simulator has no jetsam.
- Report 02 cites ActiveHard 2048 MB for WebContent on an iPhone 17 Pro, so on a device jetsam probably comes first. **`x2:crash` measures that** (§4).

### 2.6 Behaviour

| Check | Result (simulator) |
|---|---|
| Keyboard hidden 10 s and 90 s, then shown (`x2:watch`, `WasmModelUITests.testPageAcrossKeyboardHideShow`) | **The page survives.** Same page id and WebContent pid, model still loaded. The keyboard process was the same. The web view is held by a process-wide singleton and re-attached to the new controller's view. |
| Same on the iPhone Duo simulator (closed and unfolded) | Not measurable there. After Home and activate, the keyboard got **no** `viewWillDisappear`/`viewDidAppear` at all (lifecycle trace), so the page simply stayed. The UI test skips on the Duo. |
| WebContent killed (`x2:kill`, SIGKILL) | **The keyboard survives.** `webViewWebContentProcessDidTerminate` fired, and the page reloaded in 1052 ms in the keyboard (329 ms in the test host). Reloading the model took 17 ms more. |
| Dictation page at the same time | The two pages run in **different WebContent processes** (e.g. pids 14833 and 14824). Killing the model's process left the dictation page's process (17197) running. |
| Full Access off | Everything ran the same, because the simulator doesn't enforce the keyboard sandbox. The dictation page isn't created without Full Access, so only the model page existed. On a device, see §4 step 6. |
| WebGPU | `navigator.gpu` is present and the page is a secure context, but `requestAdapter()` returns **null**. The probe also times a 4096×1024 matvec when there is an adapter. |
| WASM features | SIMD: yes. Cores: 8. |

---

## 3. Risks

- **2.5.2 (executable code):** low. The kernel and JS ship inside the binary. Only weights (data) could ever be downloaded, and Apple's rule is about code. Keep it that way: no `eval` of fetched JS, no fetched `.wasm`.
- **2.5.1 (public APIs):** low. `WKWebView`, `callAsyncJavaScript` and `addBuffer` are public. The one private call is `_webProcessIdentifier` (KVC), used only in the simulator, Debug-only `kill` and pid display. Drop it before anything ships.
- **4.4.1 / keyboard trust:** the page is local, with no network. On a device, check whether the web view works with Full Access off (§4). A model must not depend on Full Access if it replaces something that works without it.
- **Battery and heat:** a WASM step is CPU-only (no ANE).
  - About 0.5 ms per word for today's model costs nothing.
  - A 100–300 MB model is 6–16 ms per word on the Mac. Expect about 2–3× that on a phone CPU: memory-bandwidth bound, 100+ MB read per step.
  - Run it once per word boundary at most, never per letter, and stop the page in Low Power Mode.
- **Memory pressure on the system:** WebContent's memory isn't the keyboard's, but it is the phone's.
  - A 300 MB page next to a big host app makes iOS reclaim something. Most likely that's the WebContent process itself, which recovers fine, but the next prediction then waits ~1–2 s.
  - Design for "the model may vanish": fall back to the in-process n-gram/LSTM, and reload lazily.
- **Cold start:** 1.3–1.9 s before the first call. It has to be warmed on appearance, like the dictation page.
- **Keyboard memory for the bridge:** +9–12 MB per extra web view. Hosting the model in the dictation page's web view would avoid a second one. But then a crash of the model takes dictation down with it (they're separate processes today, see §2.6).

## 4. Device test plan (about 15 minutes, with the owner)

Build the Debug app to the iPhone (CLAUDE.md). Open Aere › About, long-press Version to show the Developer menu, then open Developer ›
**Web View Model (X2)**. For each step, tap the button, tap the field below it so Aere comes up, and wait for the lines. Then tap
**Copy Results** and paste them to Claude.

1. **All** (about 20 s). Status, load via addBuffer, parity (i16 and f32), the 105 MB model, GPU, status.
   *Look for:* top-3 same set ≈ 98–99%; WASM round trip vs Core ML ms (Core ML on the ANE); `[X2 gpu]` adapter null or real; `avail` (the keyboard's jetsam headroom); `kb` footprint before and after.
2. **Big 305 MB.** *Look for:* the per-boundary ms on the phone CPU (Mac: 16 ms), and that `kb` didn't move.
3. **Watch Hide/Show.** Then switch to another app for 1 minute, come back and tap the field. Repeat with 5 minutes and with the screen locked.
   *Look for:* each `[X2 reappear]` line. "same page as last time" means the page survived; "new page" means iOS ended WebContent or the keyboard.
4. **Stress** (256 MB steps up to 6 GB, slower), **in Notes as well as in Aere.** First run it here with the **Stress** button. Then tap
   **Copy Stress for Notes**, open a new note with Aere up, and paste. The keyboard notices pasted text; it doesn't see a command
   typed on its own keys until it next appears.
   *Look for:* the last `[X2 stress] step …MB` line (on the Developer page afterwards, or in the Diagnostic Log). Then one of: `[X2] WebContent ended …` with a `page reloaded` line (jetsam killed WebContent; **that MB is the limit**), "page survived …MB (stopped: Out of memory)" (a JSC cap first), or the keyboard itself vanishing (it would have been charged; very important to know).
5. **Crash** (512 MB steps, no pause), with dictation used once before it in the same field. Afterwards, tap 🎤 and dictate a sentence.
   *Look for:* the termination line, whether dictation still works (separate processes), and the recovery time.
6. **Full Access off.** In Settings › Keyboards › Aere, turn Full Access off and run **Status** then **Parity**. Results only reach the field, since the App Group is off.
   *Look for:* whether the page loads at all without Full Access on a device, and whether `addBuffer` still works.
7. Optional: Instruments › Activity Monitor on the device during step 2, to read WebContent's real footprint next to the keyboard's.

## 5. Go / no-go

- **Today's next-word model: no-go for moving it.**
  - It already fits in the keyboard (9.6 MB, ANE).
  - Out of process it would save nothing (the bridge costs +9–12 MB) and add a 1.5 s cold start plus a failure mode.
- **A bigger next-word or rescoring model (30–300 MB): go for a device-validated prototype, if step 4 shows WebContent gets ≥ 1 GB under a keyboard host without the keyboard being charged.**
  - The prediction is exact (same weights, same answers), the per-word cost is small, and the keyboard's memory doesn't move.
  - A model 3–10× bigger is the realistic way to close the next-word top-3 gap (35.7% vs Apple 45.4%) without spending the 18.5 MB budget.
  - It needs training first: the synthetic sizes here only show cost.
  - Design it as an optional booster over the in-process model, warmed on appearance, with the n-gram/LSTM as the fallback.
- **A cleanup model (LLM-sized, 0.5–2 GB):** no-go on WASM-CPU.
  - Even if memory allows, a 1B-parameter model at ~16 ms per 300 MB would be about 50+ ms per token on the CPU: too slow and too hot.
  - It's only worth revisiting if step 1 shows a real WebGPU adapter on the device. Foundation Models already does cleanup out of process for free.

## 6. Reproduce

```bash
# kernel + page (scratch venv with `pip install ziglang`; any zig works)
tools/wasm_model/build.sh "<zig>" /tmp/x2kernel.wasm && node tools/wasm_model/check_node.mjs /tmp/x2kernel.wasm
# unit tests (prints X2TEST lines)
xcodebuild test -project Aere.xcodeproj -scheme Aere -destination 'id=<sim>' -only-testing:AereKeyboardTests/WasmModelTests -derivedDataPath <dd>
# any lab command in the live keyboard (prints the field)
TEST_RUNNER_X2_COMMAND="big 305" TEST_RUNNER_X2_MARKER="[X2 big" xcodebuild test-without-building … \
  -only-testing:AereKeyboardUITests/WasmModelUITests/testZZRunX2Command
tools/wasm_model/sim_memory.sh <sim udid>   # keyboard / WebContent / GPU / Networking footprints
```
