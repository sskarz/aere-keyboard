# Multilingual dictation: Parakeet v3, languages, two-language dictation (2026-11-27)

Workstream W6 of the Hex-parity effort: dictation in Spanish, French, German and Portuguese as well as English.

The owner's plan was to move everyone to NVIDIA's multilingual **Parakeet TDT 0.6B v3**, but only after a benchmark
against v2 on English. The plan said to stop if v3 was clearly worse there (over 10% relative WER, or a memory risk).

## TL;DR

- **v3 is clearly worse than v2 on English, so English-only users were not switched.**
  - Clean speech: v2 0.0%, v3 0.5% WER.
  - With noise: v3 had 2–4x v2's word error rate (SNR 20 dB: 0.48% vs 1.83%; 15 dB: 1.27% vs 3.49%; 10 dB: 4.4% vs
    8.3%).
  - NVIDIA's own model cards agree in direction, though by less: Open ASR leaderboard mean 6.05% (v2) vs 6.34% (v3),
    +5%; LibriSpeech test-clean 1.69 vs 1.93 (+14%), test-other 3.19 vs 3.59 (+13%).
  - Memory is **not** the problem. On the Mac, v3's Neural Engine copy is the same as v2's (438 MB loaded, 468 MB
    after a transcription). Its footprint peaks lower than v2's (43 MB vs 59–62 MB). Latency is the same (65 ms
    median for 4 s of audio, warm).
- **v3 goes to the people it helps: anyone who enables a language other than English.**
  - It beats Apple's on-device speech in every language tested, clean and noisy (table 2). v2 can't write those
    languages at all.
  - English-only users keep v2, byte for byte as before. The policy is one constant,
    `ParakeetModelLineup.multilingualForEnglishOnly`, kept off until the owner decides (see "Owner decisions").
- **Migration is safe.**
  - The old model stays in use while the new one downloads.
  - It is deleted only after the keyboard reports the new model ready on the Neural Engine.
  - A failed download leaves the old model in use, and the download is retried.
  - The same steps run in reverse when someone goes back to English only.
- **Two-language dictation.**
  - With v3 loaded, v3 alone writes the final text. On mixed English + Spanish clips it scores about the same as
    Apple's two-reading merge (22.5% vs 21.7%), and it is far better on one language at a time (English 0.5% vs 7.1%,
    Spanish 0% vs 2.5%).
  - Without v3 (still downloading, the memory gate, recordings over 90 s), Apple reads the recording in both languages
    and Hex's merge keeps the better reading per phrase.
  - The live caption stays one language: the one dictation listens in.
- **Per-language post-processing**: spoken punctuation, the core voice commands, fillers, Spanish lists, and the
  cleanup prompt (which writes in the dictated language and never translates). With English alone the English code
  paths run exactly as before, and the existing English tests pass unchanged.

## 1. Benchmark

### Method

- **Harness:** a Swift command-line tool on the Mac (Apple M4 Pro, macOS 27.3) linking FluidAudio 0.15.5. It is not
  in the repo; it lived in the session scratchpad, now deleted.
- **Load code:** exactly the keyboard's.
  - Preprocessor on the CPU; encoder, decoder and joint on CPU + Neural Engine.
  - `ASRConfig(parallelChunkConcurrency: 1)`.
  - v3 with `JointDecisionv3`.
- **Memory:** read the way the keyboard reads it (`phys_footprint`, `ledger_tag_neural_nofootprint`), with peaks
  sampled every 10 ms.
- **Apple:** `SpeechTranscriber` with `.audioTimeRange` and `.transcriptionConfidence` (Hex's two-language setup), run
  on the same files. Its assets were installed on the Mac for en-US, es-ES, fr-FR, de-DE and pt-BR, and released
  afterwards.
- **Corpus:** 112 clips of everyday messages, generated with `say` voices, at 16 kHz, with 0.3 s of silence before and
  0.4 s after.
  - English: 20 sentences × 2 voices (Samantha, Daniel, Karen, Moira, Reed, Shelley).
  - 15 sentences each in Spanish, French, German and Portuguese, 3 voices each.
  - 12 mixed clips, phrase-level switches between English and Spanish in the same persona (Eddy, Flo, Reed and Sandy
    in English and Spanish).
- **Noise:** seeded Gaussian white noise at fixed SNRs, three seeds per SNR for English.
- **WER:** after lower-casing and stripping punctuation, with digits mapped to words for the few numbers said.
- **Caveat:** these are TTS clips, not real speech. Clean TTS is too easy (both models make no or almost no errors),
  so the noisy runs carry the comparison. Treat the absolute numbers as relative.

### Table 1: English, v2 vs v3 (40 clips, 420 words per run)

| Condition | v2 WER | v3 WER | Apple (`SpeechTranscriber`) | v3 vs v2 (relative) |
|---|---|---|---|---|
| Clean | 0.0% (0/420) | 0.5% (2/420) | 3.3% | — (2 words) |
| SNR 20 dB, 3 seeds | 0.48% (6/1260) | 1.83% (23/1260) | 7.3% | +281% |
| SNR 15 dB, 3 seeds | 1.27% (16/1260) | 3.49% (44/1260) | 9.6% | +175% |
| SNR 10 dB, 3 seeds | 4.44% (56/1260) | 8.33% (105/1260) | 13.8% | +88% |
| SNR 5 dB | 9.0% | 13.6% | — | +51% |
| SNR 0 dB | 21.2% | 22.4% | — | +6% |
| Transcribe 4 s of audio, warm (median / p90) | 65 / 74 ms | 65 / 83 ms | 79 ms | same |
| Cold load (Core ML compile), Mac | 27.8 s | 27.0 s | — | same |
| Warm load | 0.15 s | 0.10 s | — | same |
| Footprint after load | +24 MB | +24 MB | — | same |
| Footprint peak over 40 transcriptions | 58.9–62.1 MB | 42.9–43.6 MB | — | v3 lower |
| Neural Engine ledger (load → after a transcription) | 438 → 468 MB | 438 → 468 MB | — | same |

- **v3's English errors** are substitutions under noise ("plumber … fix the thing", "the record needs", "the book he
  lent me"). v3 doesn't switch language mid-sentence on English.
- **The language hint doesn't help.** FluidAudio's v3 `language:` hint only filters scripts (Latin vs Cyrillic): v3
  with `language: .english` scored the same at 10 dB (7.4% vs 7.4%).
- **Decision:** by the owner's rule this is "clearly worse" (well over 10% relative under noise, and +13–14% on
  LibriSpeech in NVIDIA's own numbers). English-only users stay on v2.

### Table 2: v3 per language (15 clips each), against Apple and v2

| Language | v3 clean | v3 SNR 15 (3 seeds) | Apple clean | Apple SNR 15 (3 seeds) | v2 clean |
|---|---|---|---|---|---|
| Spanish | 0.0% | 1.1% | 2.5% | 4.4% | 65.8% |
| French | 5.8% | 17.1% | 9.3% | 21.5% | 83.7% |
| German | 4.2% | 24.4% | 7.7% | 25.1% | 95.1% |
| Portuguese | 1.3% | 4.1% | 2.0% | 6.3% | 94.1% |
| Median transcribe, warm | 90–290 ms (about 100 ms on a second run) | | 97–149 ms | | |

- **v3 is better than Apple in all four languages**, clean and noisy.
- **One French clip (fr-05) was garbled by v3,** a phrase-level failure ("N'oublie pas que la bibliothèque…" →
  "Loubmi placala…"). It accounts for most of v3's French errors.
- **The language hint made French slightly worse** (7.6% vs 5.8%) and nothing else changed, so Aere doesn't pass it.

### Table 3: mixed English + Spanish (12 clips, 138 words)

| Final text from | WER (clean) | Same method on English-only clips | On Spanish-only clips |
|---|---|---|---|
| v3 alone | 22.5% | 0.5% | 0.0% |
| Apple two-reading merge (Hex's `TwoLanguageMerger`), en primary | 21.7% | 7.1% | 2.5% |
| Apple merge, es primary | 21.7% | 7.1% | 2.5% |
| v3 + Apple's Spanish reading, merged | 15.9% | 2.6% | 1.9% |
| v3 + Apple's English and Spanish readings, 3-way merge | 18.1% | 1.9% | 1.9% |
| Apple English alone | 55.1% | 3.3% | — |
| Apple Spanish alone | 31.2% | — | 2.5% |
| v3 at SNR 15 | 46.9% | 3.5% | 1.1% |

- **How v3 fails on mixed speech.** It handles English followed by Spanish ("Hey, I'm on my way. Pero voy a llegar
  un poco tarde."). When the clip opens in Spanish, it often drops or garbles the Spanish ("Oye mañana tengo una
  reunión so can we move dinner…" → "So can we move dinner to Friday?").
- **Apple's merge recovers those openings,** but costs one-language dictation a lot. Its English WER more than
  doubles (3.3% → 7.1%), because the Spanish reading wins phrases of English speech.
- **A v3 + Apple hybrid was best on mixed clips** (15.9%), at a 1–2 point cost on one-language clips.
  - It needs a batch Apple reading after ✓ (about 100 ms on the Mac; unmeasured on an iPhone).
  - It needs v3's token timings, and confidences on a different scale from Apple's.
  - The sample is 12 clips. It is left as a follow-up, not shipped.

**Decision.** v3 handles code-switching about as well as Apple's merge and is much better on one language at a time,
which is most dictation. So with v3 loaded, two-language dictation is v3 alone. Apple's merge is the fallback whenever
Parakeet doesn't write the text. The live caption stays Apple's, in the dictation language.

### In the keyboard extension (simulator)

(Section 7 below: v2 and v3 loaded in the real keyboard process on the CPU through `diagnostics.parakeetAllowCPU`, a
clip injected with `diagnostics.injectAudioClip`.) The simulator has no Neural Engine and no jetsam limit, so these
numbers check that the path works; they are not device estimates.

## 2. Licences

- **Parakeet TDT 0.6B v3:**
  - Model card `nvidia/parakeet-tdt-0.6b-v3`: `license: cc-by-4.0` (checked through the Hugging Face API,
    2026-11-27).
  - FluidInference's Core ML build `FluidInference/parakeet-tdt-0.6b-v3-coreml`: also `cc-by-4.0`.
  - Credited in THIRD_PARTY_NOTICES.md, which the app's Acknowledgements page is built from.
- **Hex ports (MIT):**
  - `TwoLanguageMerge.swift` (unchanged) and its tests.
  - The Apple two-reading flow (`AppleSpeechTwoLanguage`).
  - The ES/FR/DE/PT spoken-punctuation words and guards.
  - The Spanish list table and the per-language hesitation sounds.
  - All credited in THIRD_PARTY_NOTICES.md.

## 3. Which model, and the migration

- **Shared files.**
  - `Shared/MultilingualDictation.swift` is new: `ParakeetModelVersion`, `ParakeetModelLineup`, `ParakeetMigration`,
    `DictationLanguageRouter` and `ParakeetLanguageRoute`.
  - `Shared/ParakeetSpeechModel.swift` gains the v3 manifest (`v3Files`, 26 files, 483,105,645 bytes, revision
    `7dd20fe6`), a store per version (`parakeet-tdt-0.6b-v3/`, the same `.aere-complete` marker) and
    `keyboardReadyVersion`.
- **The model each person should have** (`ParakeetModelLineup.target`):
  - v2 for English alone;
  - v3 as soon as any other language is enabled.
- **The keyboard loads, in order** (`loadOrder`):
  - the target, when it's complete;
  - else the other model, while the target downloads.
  - A version that fails to load or isn't on the Neural Engine is set aside for that process (`setAsideVersions`), so
    a v3 that can't load leaves v2 in use.
- **The migration state machine** (`ParakeetMigration.resolve`, which the app, the keyboard and the tests share):

| State | Disk | What happens |
|---|---|---|
| `fresh(target)` | nothing complete | New user: onboarding or the automatic Wi-Fi download fetches the target; Apple writes meanwhile |
| `current(v)` | only the target | Nothing to do |
| `downloading(from, to)` | `from` complete, `to` not | `from` keeps writing; `to` downloads in the background session, Wi-Fi only unless cellular was allowed, never after "Use Apple for Now" |
| `failed(from, to)` | as above, the download failed | `from` keeps writing; retried on the next launch or foreground |
| `verified(from, to)` | both complete, keyboard not yet ready on `to` | The keyboard switches on its next warm-up (or at once through the ready notification); `from` stays on disk |
| `cleanup(remove, keep)` | both (or a partial `remove`), keyboard ready on `keep` | Delete `remove`, marker first. The keyboard does it right after its load succeeds; the app checks again at launch |

- **Download.**
  - `ParakeetDownloadLayout` and `ParakeetDownloadPiece` take a version. v3's task IDs are prefixed `v3/`, so they
    can't collide with v2's same-named files.
  - v2's IDs are unchanged, so a v2 download in flight from an older build carries on.
  - The background session's delegate looks a task up in every version's layout.
  - `ParakeetDownloadPolicy.decide(…, migration:)` lets a migration run where the plan allows Parakeet (`ready`,
    `unmeasured`, `notEnglish`, `awaitingDownload`). Without a migration it decides exactly as before.
  - The free-space need stays 1.5 GB: both models sit side by side only briefly, about 950 MB plus the compiled copy.
- **The plan** (`KeyboardParakeetPlan.current`).
  - English alone decides exactly as before.
  - With other languages, "English" means "the model that's in (else the target) writes one of the enabled
    languages", and "downloaded" means "any model is in".
  - Per dictation, `KeyboardFinalTextRoute` has a new Apple reason, `.language`: the loaded model doesn't know the
    dictation language (v2 with Spanish), or, with two-language dictation, one of the two.
- **Status** (`ParakeetStatus.resolve(…, migration:)`):
  - "Parakeet writes your English. Downloading the multilingual model for your other languages (483 MB); Apple writes
    the rest until it's ready."
  - "Switching" once v3 is verified.
  - A first v3 download shows 483 MB.
  - Onboarding's size and progress use the target's size: still 464.4 MB for a new English-only user.

## 4. Dictation language

- **`DictationLanguageRouter.resolve`**:
  - **English alone:** the iPhone's locale exactly as `OnDeviceSpeechModel.preferredLocale` gave it (`followsDevice`).
  - **Otherwise:**
    - the active typing language, if it's enabled, else the first enabled one;
    - in the iPhone's region where that language is spoken there: es-MX in Mexico, es-US across Latin America and the
      US (Hex's rule), fr-CA/BE/CH, de-AT/CH, pt-PT in Portugal, else the usual region;
    - English in a region without its own Apple English gets en-US.
  - **Two-language dictation:** the other of the first two enabled languages is heard too. Typing in a third language
    keeps dictation on the first two.
- **The active typing language** is `DictationLanguageRouter.activeTypingLanguage`, a keyboard-process static.
  **W5b sets it** when the globe key or bilingual typing switches language; until then, the first enabled language is
  used.
- **Apple's live text** (`OnDeviceSpeechRuntime.prepare`):
  - It looks the model up for the router's locale and starts its download in the keyboard if it's missing.
  - A change of language drops the warm analyzer and looks up again.
  - The classic recognizer gets the same locale. Only English alone may still fall back to en-US; an enabled language
    never silently becomes English.
- **No Apple model for the language here:**
  - The keyboard records it in `DictationLanguageAvailability`, an App Group key the Languages page can show.
  - If v3 is loaded, `ParakeetOnlySpeechBackend` lets v3 write the text, with no live caption.
  - Otherwise the dictation says "Dictation in Spanish isn't available on this iPhone yet."

## 5. Per-language post-processing

All of it is keyed by `DictationLanguageRouter.currentCode`, which is "en" for English alone, so the English paths are
the ones that ran before.

- **Spoken punctuation** (`AereKeyboard/SpokenSymbolsLanguages.swift`):
  - `SpokenSymbols` now takes a `Vocabulary`. English's is built from the existing statics, so its output is
    unchanged.
  - The Spanish, French, German and Portuguese words come from Hex's tables:
    - "coma", "punto", "punto y coma", "dos puntos", "abrir/cerrar interrogación" (¿ ?), "punto y aparte", "nueva
      línea", "arroba", "punto com";
    - "virgule", "point", "point d'interrogation", "à la ligne", « guillemets »;
    - "Komma", "Punkt", "Fragezeichen", "neue Zeile", „Anführungszeichen“;
    - "vírgula", "ponto de interrogação", "nova linha", and more.
  - Guards keep prose prose:
    - determiners and prepositions before the word ("el punto", "en punto", "le point");
    - continuation words after it ("punto de vista", "point de vue");
    - for the everyday nouns (punto, point, Punkt, ponto), Hex's strict rule: a command only at the end, before a mark,
      or before a clause starter.
  - German nouns' capitals don't block "neue Zeile".
  - Emoji names stay English only.
- **Voice commands** (`AereKeyboard/VoiceCommandLanguages.swift`): the core set in each language, said on its own.
  - "borra eso", "efface ça", "lösch das", "apaga isso";
  - the last word, the sentence, everything;
  - undo;
  - stop: "para", "arrête", "stopp", "parar";
  - send: "envíalo", "envoie", "abschicken", "enviar".
  - English phrases keep working in another language. With English alone it's `VoiceCommand.phrases`, the same
    dictionary as before.
  - New line and new paragraph are spoken symbols.
- **Fillers** (`FillerWordCleaner.clean(_:language:)`):
  - Each language drops only its own hesitation sounds:
    - es "eh", "em", "mmm";
    - fr "euh", "hum";
    - de "äh", "ähm";
    - pt "hã", "hum".
  - Comma-set filler phrases go: "o sea", "du coup", "en fait", "sozusagen", "tipo".
  - Stutters collapse, with each language's intentional doubles kept ("no no", "non non").
  - English's "um" (a Portuguese word) and "er" (German "he") are never touched there.
  - French keeps its space before ? ! ; :.
  - English alone runs `clean(_:)` unchanged.
- **Lists:** Hex's Spanish list table ("primero …, segundo …"). Numbers and spoken emails stay English only (Hex has
  no rules for other languages).
- **Cleanup prompt** (`DictationCleanupInstructions`):
  - For another language, the instructions open with "The transcript is in Spanish. Write your output in Spanish…
    Never translate…", and the prompt ends "Write it in Spanish. Do not translate."
  - The fast path stays English only.
  - English instructions and prompts are byte-identical (tested for every style).

## 6. Code and tests

- **New files:**
  - `Shared/MultilingualDictation.swift`
  - `AereKeyboard/SpokenSymbolsLanguages.swift`
  - `AereKeyboard/VoiceCommandLanguages.swift`
  - `AereKeyboard/TwoLanguageMerge.swift` (Hex)
  - `AereKeyboard/TwoLanguageDictation.swift`
  - `AereKeyboardTests/MultilingualDictationTests.swift`
  - `AereKeyboardTests/TwoLanguageMergeTests.swift` (Hex)
- **Edited files:**
  - `Shared/ParakeetSpeechModel.swift`
  - `AereKeyboard/KeyboardParakeet.swift`
  - `Aere/ParakeetDownloadPlan.swift`, `Aere/ParakeetModelDownload.swift`
  - `Aere/OnboardingView.swift` (size), `Aere/AboutView.swift` (copy)
  - `AereKeyboard/SpeechRecognitionBackends.swift`
  - `AereKeyboard/WebViewDictationEngine.swift` (three small hunks: the audio copy, and the two-language merge after
    ✓)
  - `AereKeyboard/SpokenSymbols.swift`, `SpokenFormatting.swift`, `FillerWordCleaner.swift`, `DictationCleaner.swift`,
    `VoiceDictation.swift`
  - `THIRD_PARTY_NOTICES.md`, `Aere.xcodeproj` (prefix AA60)
- **Test results:** see section 7.

## 7. Simulator runs (2026-11-27)

Two simulators were cloned for this work: an iPhone Duo (iOS 27.3) and an iPhone 17 (iOS 27.2), both prepared with
`scripts/prepare-sim.sh`, using a signed Debug build. The Mac was heavily loaded by other sessions (load average about
400), and the time-budget and UI flakes below come from that.

### In the keyboard extension

Settings for these runs:
- The model was copied into the simulator's App Group.
- `diagnostics.parakeetAllowCPU` was on, so the simulator (no Neural Engine) loads it on the CPU.
- A clip was injected (`diagnostics.injectAudioClip`, 6.8–7.1 s of `say` speech, then silence until the dictation
  finished by itself).
- The dictation was driven by `testLiveDictationWhoseCaptureStallsFinishesByItself` with no stall set.

The lines below are the keyboard's own `[Parakeet]` log lines.

| Run | Model | Load | Footprint before | Peak while transcribing | Transcribe (14.4 s of audio, CPU) | Result |
|---|---|---|---|---|---|---|
| English only, English clip | v2 | 3.9 s | 52.8 MB | 124.9 MB | 5.45 s | Parakeet's text inserted |
| Spanish enabled, v2 and v3 on disk, English clip | v3 | 4.2 s | 52.0 MB | 107.8 MB | 2.48 s | Parakeet's text inserted; then **"removed v2 after switching to v3"**, only `parakeet-tdt-0.6b-v3` left |
| Spanish first, two-language on, Spanish clip | v3 | 0.1 s | 49.8 MB | 106.2 MB | 4.61 s | No Apple model in the simulator, so the **Parakeet-only** path ran; "Puedes comprar pan y leche cuando vuelvas a casa esta noche. Creo que…" inserted |

- **Footprints:** on the CPU the weights count in the footprint, so these are not device numbers. They do show v3 is
  no heavier than v2 in the extension (peak 107.8 vs 124.9 MB).
- **Two-language Apple merge:** not runnable in the simulator. Apple's models aren't there ("Two languages: no Apple
  model for es-US+en"), which is the expected log line.
- **One run was lost:** a mic tap landed on the bar's suggestion instead of the mic, and the rerun passed. That is
  the test's coordinate fallback, not the dictation.

### Test results

**Unit tests, AereKeyboardTests, the whole suite:**
- iPhone Duo: 858 executed, 16 skipped, 2 failed.
- iPhone 17: 858 executed, 16 skipped, 2 failed.
- The same two failed on both simulators, and both are timing budgets in code this work doesn't touch:
  - `LanguageModelTests.testDecoderLatency`: 5.97 ms and 6.30 ms against a 5 ms budget.
  - `PerformanceBenchmarks.testPerfNeuralBoundaryStep`: 222 ms against 200 ms. It passed when rerun alone.
  - On the base commit (9d79786), built on the same simulator under the same load, `testDecoderLatency` failed the
    same way.
- New and touched suites all pass:
  - `MultilingualDictationTests` 23/23;
  - `TwoLanguageMergeTests` 11/11;
  - `SpokenSymbolsTests` 13/13;
  - `ParakeetRoutingTests` 26/26 (1 opt-in skip);
  - `ParakeetDownloadTests` 14/14;
  - the English voice, formatting and cleanup suites unchanged.

**UI tests, AereKeyboardUITests (73 tests):**
- iPhone 17: 42 passed, 24 skipped (opt-in and Duo-only), and 7 failed on the first run, all with "The Aere keyboard
  is not the active keyboard / keys must come up", a mic not found, or an app-page wait. All 7 passed when rerun.
- iPhone Duo, unfolded (iOS 27.3): 52 passed, 19 skipped, and 2 failed on the first run: the bar height after the
  ••• menu (44.8 vs 50 pt), and Apple's keyboard coming up on a fast re-show. Both passed when rerun.
- Duo closed: not run (time; nothing in this work touches layout).
- **Simulator note:** the first Duo clone used the `iOS-27-2-iPhone19-4` runtime, where `XCUIDevice.hinge` is
  "unsupported on this device", so every test failed in setUp. The Duo was re-cloned from the iOS 27.3 Duo.

## 8. Device checklist (iPhone, iOS 27)

The big unknown is F2: v3's memory inside the keyboard on a real iPhone.

1. **v3 on the Neural Engine in the keyboard.**
   - Enable Spanish, let v3 download, open the keyboard.
   - The App Group log should show `[Parakeet] loaded v3 in … s (cold)` with the neural ledger rising about 470 MB.
     A `not on the Neural Engine` line means v2 stays in use.
   - Record the compile time; Hex measured 15–17 s for v2.
2. **Footprint while dictating with v3.** Ten dictations in Spanish and English: `[Parakeet] final text: Parakeet,
   limit …, footprint before …, peak …`.
   - Compare with v2 on the same phone.
   - The peak must stay under the 131 MB budget (`KeyboardParakeetBudget`); the Mac's v3 peak was 17 MB under v2's.
3. **The migration end to end.**
   - With v2 in, enable Spanish and confirm v2 still writes English during the download.
   - Once v3 is ready, the log should show `removed v2 after switching to v3`, and Settings › Dictation should show
     "Ready".
   - Disable Spanish: v2 downloads again, v3 stays in use until then, and v3 is removed after.
4. **A forced v3 failure** (airplane mode mid-download): v2 keeps writing, and Home says it resumes on Wi-Fi.
5. **Apple's live text per language.** Dictate in each of es, fr, de and pt.
   - Check the caption and the asset download for a language whose Apple model isn't on the phone.
   - Check "not available on this iPhone" with a language Apple lacks and v3 not loaded.
6. **Two-language dictation, with v3 and without it** (v3 removed). Mixed English/Spanish sentences: the final text,
   and the time ✓ takes with Apple's two readings (capped at 3 s).
7. **Spoken punctuation and commands in each language with Parakeet v3 and with Apple.** Apple's SpeechTranscriber
   writes some marks itself (French "point", German "Komma"); the rules should not double them.
8. **Cleanup in each language with Apple Intelligence on.** It must not come back in English.

## 9. Owner decisions

- **English-only users on v3?** Not recommended on these numbers. If accepted anyway, set
  `ParakeetModelLineup.multilingualForEnglishOnly = true`, and the same migration moves everyone.
- **Copy for the Languages page (W5b's):**
  - Two-language dictation footer: "Dictation hears your first two languages and keeps the better reading per phrase.
    With the multilingual Parakeet downloaded, it writes both itself."
  - Download note when a first non-English language is added: "Dictating in Español uses Parakeet's multilingual
    model (483 MB, downloads on Wi-Fi). Until it's ready, Apple writes it and Parakeet keeps writing your English."
  - Unavailable: "Dictation in Deutsch isn't available on this iPhone yet."
- **The v3 + Apple hybrid** (15.9% on mixed clips): worth trying on real bilingual speech.
- **A smaller download: not recommended.** v3's int4 encoder (`EncoderInt4.mlmodelc`, 298 MB instead of 445 MB; about
  336 MB in all) was measured too, and it loses too much accuracy:
  - clean English 1.7% (int8 0.5%), and English at 15 dB 10.3% (int8 3.5%);
  - German 25.4% (int8 4.2%), French 11.6% (5.8%), Portuguese 7.8% (1.3%), Spanish 3.8% (0%);
  - Neural Engine 299 → 329 MB (int8 438 → 468 MB).
