# Aere launch video (Remotion)

Spec: `STORYBOARD.md`. Two compositions from one set of scenes:

- `Vertical` 1080x1920, 60 fps, 2100 frames (35 s)
- `Landscape` 1920x1080, same scenes re-laid out (device left, words right)

```sh
npm install
npm run studio          # preview
npm run render          # out/Vertical.mp4 + out/Landscape.mp4 (H.264, yuv420p, crf 18)
```

## Files

- `src/media.ts`: **the one file to edit** to swap stills for footage and to turn sound on.
- `src/theme.ts`: brand tokens, scene timing (frames), benchmark numbers.
- `src/Video.tsx`: the scene list; `src/scenes/*`: one file per scene (2-4 share `PhoneStory.tsx`).
- `src/components/`: `devices.tsx` (our drawn iPhone 17 Pro and iPhone Duo), `sketch.tsx` (wobbly
  borders, checker shadow), `Untangle.tsx` (the animated mark), `ink.tsx` (handwriting, strikes,
  typing, pops), `base.tsx` (fonts, captions, `DeviceScreen`).

## Footage and sound

Every device screen reads its source from `SCREENS` in `src/media.ts`. Real takes are `kind: 'clip'`
sources: a list of segments in SECONDS of the clip (from `public/footage/manifest.json`), each with its
own speed, played back to back; the last frame holds. Scenes call `clipAt(source, seconds)` so overlays
(underlines, handwriting, captions) and sound cues land on the clip's real moments automatically, and
`STILLS` in the same file has the screenshot fallbacks.

Scene 3 (Casual / Polished / Bullet List) is a drawn card, not footage.

Sound is on: `MUSIC_FILE` (one line) picks the music bed, `AUDIO.enabled` turns all sound off, and
`SFX` lists the cues (global frames, derived from the scene timing and clip moments).

## Fonts (internal render only)

`public/fonts/` holds copies of macOS system fonts, used only to render this video on this Mac:
`NewYorkItalic.ttf` (headings), `SFNSRounded.ttf` (body), `Noteworthy.ttc` with `BradleyHandBold.ttf`
as fallback (handwriting). They are Apple's fonts, licensed for use on Apple platforms: don't
redistribute them or commit them to a public repo.

## Note

In the agent sandbox the Chrome Headless Shell that Remotion downloads into `node_modules/.remotion`
would not start, so renders were made with `--browser-executable` pointing at another copy. On a
normal shell `npm run render` should work as is.

## Files not in git
- `public/fonts/`: copy NewYorkItalic.ttf and SFNSRounded.ttf (and the handwriting font) from /System/Library/Fonts. Apple's fonts, not for redistribution.
- `public/audio/*.wav`: run `python3 public/audio/make_audio.py` (sound effects and the synth bed) and `python3 public/audio/make_loop_tracks.py` (music built from GarageBand's Apple Loops; the video uses `candidates/C_moving_on_bells.wav`).
- `out/`: the renders. `npm run render`, then normalize the audio as described in the launch notes.
