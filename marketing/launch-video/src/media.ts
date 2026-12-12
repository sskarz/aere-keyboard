// ONE place to swap stills / footage and to set the sound.
//
// A screen source is one of:
//   still: {kind: 'still', src: 'stills/17pro-messages.png'}
//   video: {kind: 'video', src: 'footage/x.mp4', trimBefore: 90, playbackRate: 1}   (frames at 60 fps)
//   clip:  {kind: 'clip', src: 'footage/x.mp4', segs: [{from: 2.0, to: 2.9}, {from: 2.9, to: 9.3, rate: 3}, ...]}
//          Segments are in SECONDS of the clip (see public/footage/manifest.json) and play back to back;
//          `rate` speeds a segment up. After the last segment the last frame holds.
//          Scenes use clipAt() to put overlays exactly on the clip's real moments.
// Paths are relative to public/.

import {T, STORY, DUO_INNER_START} from './theme';

export const FPS_MEDIA = 60;

export type Seg = {from: number; to: number; rate?: number};
export type ScreenSource =
  | {kind: 'still'; src: string}
  | {kind: 'video'; src: string; trimBefore?: number; playbackRate?: number; muted?: boolean}
  | {kind: 'clip'; src: string; segs: Seg[]};

export const segFrames = (s: Seg) => Math.round(((s.to - s.from) * FPS_MEDIA) / (s.rate ?? 1));
export const clipLength = (segs: Seg[]) => segs.reduce((a, s) => a + segFrames(s), 0);

/** Local frame (from the start of the source) at which clip second `t` is shown. */
export const clipAt = (src: ScreenSource, t: number): number => {
  if (src.kind !== 'clip') return 0;
  let acc = 0;
  for (const s of src.segs) {
    if (t >= s.from && t <= s.to) return acc + Math.round(((t - s.from) * FPS_MEDIA) / (s.rate ?? 1));
    acc += segFrames(s);
  }
  return acc;
};

export const SCREENS = {
  // Scene 2 (360 f): real take. mic 2.6, ink 2.6-9.3 (sped up 3x), check 9.4, untangle 9.4-10.0,
  // cleaning up 10.6, "Dinner at six?" lands 11.67.
  story: {
    kind: 'clip',
    src: 'footage/17pro-dictate.mp4',
    segs: [
      {from: 1.9, to: 2.9},
      {from: 2.9, to: 9.3, rate: 3},
      {from: 9.3, to: 10.2},
      {from: 10.2, to: 11.67, rate: 2},
      {from: 11.67, to: 13.5},
    ],
  } as ScreenSource,
  // Scene 3 (240 f): the styles beat is composited (drawn card), over the end of the same take.
  storyStyles: {kind: 'clip', src: 'footage/17pro-dictate.mp4', segs: [{from: 13.5, to: 17.5}]} as ScreenSource,
  // Scene 4 (240 f): real take, "no way, question mark, laughing emoji" -> "No way? 😂" at 9.42.
  storySymbols: {
    kind: 'clip',
    src: 'footage/17pro-emoji.mp4',
    segs: [
      {from: 2.2, to: 2.8},
      {from: 2.8, to: 7.8, rate: 4},
      {from: 7.8, to: 9.42, rate: 1.6},
      {from: 9.42, to: 11.0},
    ],
  } as ScreenSource,
  // Scene 5: cover screen, full keyboard (before the mic tap) ...
  duoCover: {kind: 'clip', src: 'footage/duo-closed.mp4', segs: [{from: 0.6, to: 3.2}]} as ScreenSource,
  // ... then unfolded (starts at local frame DUO_INNER_START): split keyboard, ink bar across, lands 15.82
  duoInner: {
    kind: 'clip',
    src: 'footage/duo-open.mp4',
    segs: [
      {from: 2.75, to: 3.75},
      {from: 3.75, to: 11.5, rate: 5},
      {from: 11.5, to: 15.82, rate: 3},
      {from: 15.82, to: 17.0},
    ],
  } as ScreenSource,
  // Scene 6 (180 f): divider resize 8.6-10.0, then S / L / XL / M taps at 13.0 / 14.4 / 15.8 / 17.2.
  // The drag-and-drop (3-6.7 s) is left out.
  editor: {
    kind: 'clip',
    src: 'footage/17pro-editor.mp4',
    segs: [
      {from: 8.3, to: 10.1, rate: 1.5},
      {from: 12.8, to: 17.45, rate: 3},
    ],
  } as ScreenSource,
};

// Fallback stills (swap any entry above for one of these to go back to screenshots).
export const STILLS = {
  story: {kind: 'still', src: 'stills/17pro-messages.png'} as ScreenSource,
  duoCover: {kind: 'still', src: 'stills/duo-closed-messages.png'} as ScreenSource,
  duoInner: {kind: 'still', src: 'stills/duo-unfolded-messages-dictation.png'} as ScreenSource,
  editor: {kind: 'still', src: 'stills/17pro-bottom-row-editor.png'} as ScreenSource,
};

// Sound. `at` is the GLOBAL frame (60 fps). Set enabled: false for a silent render.
export const MUSIC_FILE = 'audio/candidates/C_moving_on_bells.wav'; // <- swap the music here
export const AUDIO = {
  enabled: true,
  music: {src: MUSIC_FILE, volume: 0.4, fadeInFrames: 45, fadeOutFrames: 120},
  // filled in by cues() in Video.tsx from the scene timing + clip moments, see there
};

// ---- sound cues (global frames), derived from the scene timing and the clips' real moments ----
const story = (src: ScreenSource, t: number, sceneStart: number) => T.story.from + sceneStart + clipAt(src, t);
const duo = (t: number) => T.s5.from + DUO_INNER_START + clipAt(SCREENS.duoInner, t);
export const SFX: {src: string; at: number; volume: number; startFrom?: number}[] = [
  {src: 'audio/sfx_pen_scribble.wav', at: 6, volume: 0.35}, // the mark scribbles on
  {src: 'audio/sfx_whoosh.wav', at: T.story.from - 4, volume: 0.22}, // phone comes up
  {src: 'audio/sfx_pen_scribble.wav', at: story(SCREENS.story, 2.62, STORY.s2), volume: 0.3}, // ink starts
  {src: 'audio/sfx_done_chime.wav', at: story(SCREENS.story, 9.4, STORY.s2), volume: 0.3}, // check
  {src: 'audio/sfx_tick.wav', at: T.story.from + STORY.s3 + 80, volume: 0.35}, // style flips
  {src: 'audio/sfx_tick.wav', at: T.story.from + STORY.s3 + 160, volume: 0.35},
  {src: 'audio/sfx_pen_scribble.wav', at: story(SCREENS.storySymbols, 2.57, STORY.s4), volume: 0.3},
  {src: 'audio/sfx_done_chime.wav', at: story(SCREENS.storySymbols, 7.9, STORY.s4), volume: 0.25},
  {src: 'audio/sfx_pop.wav', at: story(SCREENS.storySymbols, 9.42, STORY.s4), volume: 0.5}, // 😂 lands
  {src: 'audio/sfx_whoosh.wav', at: T.s5.from - 4, volume: 0.22},
  // hinge flat at local 230; the latch is 0.22 s (13 f) into the file
  {src: 'audio/sfx_hinge_click.wav', at: T.s5.from + 230 - 13, volume: 0.5},
  {src: 'audio/sfx_pen_scribble.wav', at: duo(3.77), volume: 0.25},
  {src: 'audio/sfx_done_chime.wav', at: duo(11.6), volume: 0.22},
  {src: 'audio/sfx_whoosh.wav', at: T.s6.from - 4, volume: 0.2},
  {src: 'audio/sfx_tick.wav', at: T.s6.from + clipAt(SCREENS.editor, 13.0), volume: 0.4}, // S
  {src: 'audio/sfx_tick.wav', at: T.s6.from + clipAt(SCREENS.editor, 14.4), volume: 0.4}, // L
  {src: 'audio/sfx_tick.wav', at: T.s6.from + clipAt(SCREENS.editor, 15.8), volume: 0.4}, // XL
  {src: 'audio/sfx_tick.wav', at: T.s6.from + clipAt(SCREENS.editor, 17.2), volume: 0.4}, // M
  {src: 'audio/sfx_whoosh.wav', at: T.s7.from - 4, volume: 0.2},
  {src: 'audio/sfx_count_ticks_run.wav', at: T.s7.from + 12, volume: 0.25}, // numbers count up
  {src: 'audio/sfx_count_ticks_run.wav', at: T.s7.from + 132, volume: 0.25},
  {src: 'audio/sfx_count_ticks_run.wav', at: T.s7.from + 252, volume: 0.25},
  {src: 'audio/sfx_whoosh.wav', at: T.s8.from - 4, volume: 0.2},
  {src: 'audio/sfx_pop.wav', at: T.s8.from + 54, volume: 0.35}, // testflight stamp
];
