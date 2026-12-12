# Launch video audio

Every `.wav` here is original and synthesized by `make_audio.py`, using only ffmpeg's `aevalsrc` (maths plus its `random()` noise) and stock ffmpeg filters. There are no samples and no third-party audio, so there is nothing to license or credit. To rebuild everything, run `python3 make_audio.py` (it takes about 3 s).

All files are 48 kHz, 24-bit PCM WAV. Each one is peak-normalized to the level in the table, and every peak is at or below -6 dBFS (the bed is at -10). I checked them with `astats` (peak, DC offset) and `ebur128` (loudness, true peak) and looked at waveform and spectrum plots. I could not listen to them, so give them a quick listen in Remotion before you lock the mix.

## SFX

| File | Length | Peak | Use (scene) | How it's made |
|---|---|---|---|---|
| `sfx_pen_scribble.wav` | 0.60 s | -9 dBFS | 1 (mark scribbles), 2 (ink in the dictation bar) | White noise band-passed to 1.5–5.2 kHz with a presence bump at 3.4 kHz. It is amplitude-modulated into about 4–7 irregular strokes (7.3 Hz wobbling at 2.3 Hz), plus a quiet grainy 5.5–9 kHz layer. |
| `sfx_tick.wav` | 70 ms | -8 dBFS | key taps (6), chip changes (3) | A 1.9 kHz sine with a fast decay and a tiny noise transient, filtered to 300 Hz–5.5 kHz. |
| `sfx_done_chime.wav` | 1.56 s | -6 dBFS | 2 (✓ → text lands) | Two rising bell-ish tones, G5 then C6 0.13 s later: a sine with soft 2nd and 3rd harmonics, plus a short 3-tap room echo. |
| `sfx_pop.wav` | 0.18 s | -6 dBFS | 4 (😂 and ? appear) | A sine sweeping up from 300 to 950 Hz with a fast decay and a 2 ms attack, low-passed at 5 kHz. |
| `sfx_whoosh.wav` | 0.70 s | -8 dBFS | scene changes, phone slide-up (2) | Two noise layers: a low one (under 900 Hz) swells, then a band-passed 2.4 kHz layer peaks later, so it reads as a soft sweep. |
| `sfx_hinge_click.wav` | 0.45 s | -6 dBFS | 5 (Duo unfold) | A quiet band-passed friction swish for 0–0.24 s, then a latch at 0.22 s (150 Hz thunk, 1.35 kHz tick, noise snap) and a softer settle click at 0.265 s. Line the latch at 0.22 s up with the moment the hinge goes flat. |
| `sfx_count_tick.wav` | 50 ms | -10 dBFS | 7 (one tick per number step) | A 1.5 kHz sine with a fast decay. |
| `sfx_count_ticks_run.wav` | 1.20 s | -10 dBFS | 7 (big number counting up) | 16 ticks 75 ms apart, rising from 1300 to 1900 Hz and getting slightly louder. Trim it to the count-up length. |

The SFX are soft and short, with no harsh highs (everything is low-passed at 4–9 kHz). Under music, start at around 0 dB for the chime and pop and about -4 dB for the ticks and scribble.

## Music bed (fallback): `music_bed_synth.wav`

- 36.0 s, stereo, -20.2 LUFS integrated, peak -10 dBFS, 1.5 s fade in and 3.5 s fade out.
- The tempo is 96 BPM, with one chord per bar (2.5 s): Bbmaj7, Fmaj7, Am7, Dm9, looping. The last bar (32.5–36 s) holds Fmaj7 so it resolves under the logo. Bar lines fall at 2.5 s multiples. Scene cuts at 3, 9, 13 and 23 s are close to bars but not on them.
- Layers:
  - A sine/detuned-sine pad.
  - A marimba-like eighth-note arpeggio, which comes in at 2.5 s and has a dotted-eighth echo.
  - A soft sine bass on beats 1 and 3.
  - A barely audible off-beat noise shaker from 5 s.
  - A convolution reverb built from a decaying-noise impulse, a light vibrato for tape wobble, and a low-pass at 8 kHz.

**How good is it?** It is pleasant and inoffensive, and it is clearly a synth sketch rather than a produced track.
- The pad breathes in and out at each bar line, because each chord fades in and out to avoid clicks. That reads as a slow swell, not a sustained pad.
- The "marimba" is a sine with one overtone, so it sounds more like a soft music box than real wood.
- The track has no groove or real drums, and it doesn't build.

It is fine as a quiet bed if you can't clear a track, and it has zero licensing or Content ID risk. A real track from the list below will sound noticeably more finished.

## Music candidates (not downloaded; confirm before downloading)

| # | Track | Artist | Page | Direct download | License | Duration | BPM | Content ID / risk |
|---|---|---|---|---|---|---|---|---|
| 1 | First Snow | HoliznaCC0 (album *Winter Lofi*, 2023) | https://freemusicarchive.org/music/holiznacc0/winter-lofi/first-snowmp3/ | None visible. FMA download needs a login. | CC0 1.0, stated on the track page: https://creativecommons.org/publicdomain/zero/1.0/ | 2:54 | Not listed | Low. The artist dedicates everything to CC0 ("use how you want"), and no Content ID claim appears on the page. Tagged instrumental, chill-out, minimalism, lo-fi. |
| 2 | Spring At Last | HoliznaCC0 (album *Spring at last (LOFI TAPE)*, 2022) | https://freemusicarchive.org/music/holiznacc0/spring-at-last-lofi-tape/spring-at-last/ | None visible (login) | CC0 1.0: https://creativecommons.org/publicdomain/zero/1.0/ | 2:17 | Not listed | Low. This is lo-fi hip-hop, so it probably has a beat (I didn't listen), and it may be busier than the brand wants. |
| 3 | Chill Lofi Epiano Loop 80 BPM | holizna (Freesound #629170) | https://freesound.org/people/holizna/sounds/629170/ | `https://freesound.org/people/holizna/sounds/629170/download/629170__holizna__chill-lofi-epiano-loop-80-bpm.wav` (needs a Freesound login; 35 MB, 192 kHz/32-bit WAV) | CC0 1.0: http://creativecommons.org/publicdomain/zero/1.0/ | 0:24 (loop) | 80 | Low. It is a sample-pack loop, so loop it 1.5× to cover 36 s. It is under the 90–110 BPM brief, so it could be sped up about 12% to 90 BPM. It is the most "soft keys, minimal" candidate. |
| 4 | Kalimba Soft Background Loop | DailyJoy (Pixabay) | https://pixabay.com/music/beats-kalimba-soft-background-loop-156439/ | None visible ("Free download" button, MP3) | Pixabay Content License (no attribution needed; you can't resell it as standalone music): https://pixabay.com/service/license-summary/ | 1:09 | Not listed | Medium-low. No "Content ID Registered" note appears on the page today. Pixabay tracks are sometimes registered later, so check the page again before posting. Soft kalimba, warm pads, a subtle beat. It is the closest match to the marimba mood. |

Rejected: **"Lofi Loop – Hopeful City" by Sonican** (Pixabay, https://pixabay.com/music/pop-lofi-loop-hopeful-city-321581/). It fits the mood, but its page says **"Content ID Registered"**, so it would be likely to draw claims. Tracks marked CC BY (for example many Kevin MacLeod or Ketsa tracks) and the Looperman loops were also skipped, because they need attribution or have custom terms.

Notes:
- CC0 means there is no attribution requirement. Holizna says credit is appreciated, and a "music: holizna (cc0)" line in the post would be a nice touch.
- X doesn't run YouTube Content ID, but a track registered with a fingerprinting service can still get the video claimed when it's reposted to YouTube or Instagram. That is why the Content ID column matters.
- I haven't verified BPM or vocals by ear. The FMA pages mark the tracks as instrumental.
