import React, {useEffect, useState} from 'react';
import {
  AbsoluteFill,
  Freeze,
  Sequence,
  Img,
  OffthreadVideo,
  continueRender,
  delayRender,
  interpolate,
  staticFile,
  useCurrentFrame,
  useVideoConfig,
  Easing,
  spring,
} from 'remotion';
import {C, FONT, S} from '../theme';
import {segFrames, type ScreenSource} from '../media';

// ---------- fonts (local files in public/fonts, see README) ----------
const FACES: [string, string, FontFaceDescriptors][] = [
  ['AereSerif', 'fonts/NewYorkItalic.ttf', {style: 'italic', weight: '100 1000'}],
  ['AereRounded', 'fonts/SFNSRounded.ttf', {style: 'normal', weight: '100 1000'}],
  ['AereHand', 'fonts/Noteworthy.ttc', {style: 'normal', weight: '100 1000'}],
  ['AereHand2', 'fonts/BradleyHandBold.ttf', {style: 'normal', weight: '100 1000'}],
];
let fontsPromise: Promise<void> | null = null;
const loadFonts = () => {
  if (!fontsPromise) {
    fontsPromise = Promise.all(
      FACES.map(async ([family, file, desc]) => {
        try {
          const f = new FontFace(family, `url(${staticFile(file)})`, desc);
          await f.load();
          document.fonts.add(f);
        } catch (e) {
          console.warn('font failed', family, e);
        }
      }),
    ).then(() => undefined);
  }
  return fontsPromise;
};
export const useFonts = () => {
  const [handle] = useState(() => delayRender('fonts'));
  useEffect(() => {
    loadFonts().then(() => continueRender(handle));
  }, [handle]);
};

// ---------- layout ----------
export const useLand = () => {
  const {width, height} = useVideoConfig();
  return width > height;
};

// ---------- easing helpers ----------
export const pen = Easing.bezier(0.3, 0, 0.2, 1); // the pen accelerates and lands softly
export const move = Easing.bezier(0.6, 0, 0.2, 1);
export const ramp = (f: number, a: number, b: number, ease = pen) =>
  interpolate(f, [a, b], [0, 1], {extrapolateLeft: 'clamp', extrapolateRight: 'clamp', easing: ease});

// ---------- paper ----------
export const Paper: React.FC = () => (
  <AbsoluteFill style={{background: C.paper}}>
    <svg width="100%" height="100%" style={{position: 'absolute', inset: 0}}>
      <defs>
        <pattern id="aere-dots" width={S.dot} height={S.dot} patternUnits="userSpaceOnUse">
          <circle cx={S.dot / 2} cy={S.dot / 2} r={S.dotR} fill={C.dots} />
        </pattern>
      </defs>
      <rect width="100%" height="100%" fill="url(#aere-dots)" />
    </svg>
  </AbsoluteFill>
);

// ---------- scene envelope: fade + lift in, fade out ----------
export const Envelope: React.FC<{
  dur: number;
  inF?: number;
  outF?: number;
  children: React.ReactNode;
}> = ({dur, inF = 16, outF = 16, children}) => {
  const f = useCurrentFrame();
  const o = Math.min(ramp(f, 0, inF), 1 - ramp(f, dur - outF, dur));
  return <AbsoluteFill style={{opacity: o}}>{children}</AbsoluteFill>;
};

// ---------- device screen: still or footage ----------
export const DeviceScreen: React.FC<{
  source: ScreenSource;
  width: number;
  height: number;
  radius?: number;
  /** Optional crop: the media is drawn at mediaWidth x mediaHeight, offset by left/top. */
  media?: {width: number; height: number; left: number; top: number};
  style?: React.CSSProperties;
}> = ({source, width, height, radius = 0, media, style}) => {
  const mStyle: React.CSSProperties = media
    ? {position: 'absolute', width: media.width, height: media.height, left: media.left, top: media.top}
    : {position: 'absolute', width: '100%', height: '100%', objectFit: 'cover', objectPosition: 'top'};
  return (
    <div
      style={{
        position: 'absolute',
        width,
        height,
        borderRadius: radius,
        overflow: 'hidden',
        background: '#fff',
        ...style,
      }}
    >
      {source.kind === 'still' ? (
        <Img src={staticFile(source.src)} style={mStyle} />
      ) : source.kind === 'video' ? (
        <OffthreadVideo
          src={staticFile(source.src)}
          trimBefore={source.trimBefore}
          playbackRate={source.playbackRate ?? 1}
          muted={source.muted ?? true}
          style={mStyle}
        />
      ) : (
        <ClipSegments source={source} mStyle={mStyle} />
      )}
    </div>
  );
};

// Segments of one clip played back to back (each with its own speed); the last frame holds after.
const ClipSegments: React.FC<{source: Extract<ScreenSource, {kind: 'clip'}>; mStyle: React.CSSProperties}> = ({
  source,
  mStyle,
}) => {
  let acc = 0;
  const last = source.segs[source.segs.length - 1];
  const parts = source.segs.map((sg, i) => {
    const d = segFrames(sg);
    const from = acc;
    acc += d;
    return (
      <Sequence key={i} from={from} durationInFrames={d} layout="none">
        <OffthreadVideo
          src={staticFile(source.src)}
          trimBefore={Math.round(sg.from * 60)}
          playbackRate={sg.rate ?? 1}
          muted
          style={mStyle}
        />
      </Sequence>
    );
  });
  return (
    <>
      {parts}
      <Sequence from={acc} layout="none">
        <Freeze frame={0}>
          <OffthreadVideo src={staticFile(source.src)} trimBefore={Math.round(last.to * 60) - 1} muted style={mStyle} />
        </Freeze>
      </Sequence>
    </>
  );
};

// ---------- text ----------
// "Write in": text appears left to right as if written (clip-path reveal).
export const WriteIn: React.FC<{
  progress: number;
  children: React.ReactNode;
  style?: React.CSSProperties;
}> = ({progress, children, style}) => (
  <div
    style={{
      clipPath: `inset(-20% ${(1 - progress) * 106 - 6}% -30% -2%)`,
      display: 'inline-block',
      ...style,
    }}
  >
    {children}
  </div>
);

export const Heading: React.FC<{
  children: React.ReactNode;
  size: number;
  style?: React.CSSProperties;
}> = ({children, size, style}) => (
  <div
    style={{
      fontFamily: FONT.serif,
      fontStyle: 'italic',
      fontWeight: 700,
      fontSize: size,
      lineHeight: 1.08,
      letterSpacing: -size * 0.012,
      color: C.ink,
      whiteSpace: 'pre',
      ...style,
    }}
  >
    {children}
  </div>
);

// A big caption: written in, optionally underlined in red, fades out at `end`.
export const Caption: React.FC<{
  text: string;
  start: number;
  end?: number;
  size: number;
  underline?: boolean;
  align?: 'left' | 'center';
  style?: React.CSSProperties;
}> = ({text, start, end = 1e9, size, underline = false, align = 'center', style}) => {
  const f = useCurrentFrame();
  const writeDur = Math.min(40, 10 + text.length * 1.6);
  const p = ramp(f, start, start + writeDur);
  const out = 1 - ramp(f, end - 14, end);
  const u = ramp(f, start + writeDur - 4, start + writeDur + 18);
  return (
    <div style={{textAlign: align, opacity: out, ...style}}>
      <div style={{display: 'inline-block', position: 'relative'}}>
        <WriteIn progress={p}>
          <Heading size={size}>{text}</Heading>
        </WriteIn>
        {underline ? (
          <svg
            style={{position: 'absolute', left: 0, bottom: -size * 0.12, overflow: 'visible', clipPath: `inset(-200% ${(1 - u) * 100}% -200% -10%)`}}
            width="100%"
            height={size * 0.2}
            viewBox="0 0 100 10"
            preserveAspectRatio="none"
          >
            <path
              d="M1 6 C 25 3, 55 8, 99 4"
              fill="none"
              stroke={C.red}
              strokeWidth={S.border * 1.1}
              strokeLinecap="round"
              vectorEffect="non-scaling-stroke"
            />
          </svg>
        ) : null}
      </div>
    </div>
  );
};

// The red text cursor, blinking (on 30 f / off 22 f, like the app's caret).
export const Caret: React.FC<{h: number; w?: number; blink?: boolean; style?: React.CSSProperties}> = ({
  h,
  w,
  blink = true,
  style,
}) => {
  const f = useCurrentFrame();
  const on = !blink || f % 52 < 30;
  return (
    <span
      style={{
        display: 'inline-block',
        width: w ?? Math.max(4, h * 0.07),
        height: h,
        background: C.red,
        opacity: on ? 1 : 0,
        verticalAlign: 'middle',
        borderRadius: 2,
        ...style,
      }}
    />
  );
};

// ---------- camera push-in ----------
// p: 0..1 how far in; z: zoom at p = 1; focus: point (in frame px) that ends up at `to`.
export const camera = (p: number, z: number, focus: {x: number; y: number}, to: {x: number; y: number}) => {
  const s = 1 + (z - 1) * p;
  const X = focus.x + (to.x - focus.x) * p - focus.x * s;
  const Y = focus.y + (to.y - focus.y) * p - focus.y * s;
  return {
    s,
    X,
    Y,
    style: {transform: `translate(${X}px, ${Y}px) scale(${s})`, transformOrigin: '0 0'} as React.CSSProperties,
    map: (x: number, y: number) => ({x: x * s + X, y: y * s + Y}),
  };
};
// Smooth in/out windows: [[inAt, outAt], ...] -> 0..1 (spring eased).
export const pushes = (f: number, fps: number, windows: [number, number][], dur = 50) =>
  Math.max(
    0,
    ...windows.map(
      ([a, b]) =>
        spring({frame: f - a, fps, config: {damping: 200}, durationInFrames: dur}) -
        spring({frame: f - b, fps, config: {damping: 200}, durationInFrames: dur}),
    ),
  );
