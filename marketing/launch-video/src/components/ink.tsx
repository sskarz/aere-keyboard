import React from 'react';
import {useCurrentFrame, spring, useVideoConfig} from 'remotion';
import {C, FONT, S} from '../theme';
import {noise} from './sketch';
import {Caret, ramp} from './base';

// Horizontal scribble of shrinking loops (like the mark), which straightens into one line.
export const scribblePath = (w: number, h: number, straighten: number, loops = 7, seed = 2) => {
  const n = 260;
  const T = loops * Math.PI * 2;
  const pts: string[] = [];
  for (let i = 0; i <= n; i++) {
    const u = i / n;
    const t = u * T;
    const size = (0.55 + 0.45 * Math.abs(noise(seed, Math.floor(t / (Math.PI * 2)) * 1.7))) * h * 0.42;
    const k = w / T;
    const lx = u * w;
    const x = k * t - size * 0.9 * Math.sin(t);
    const y = h / 2 - size * Math.cos(t) + size * 0.2;
    const local = Math.min(1, Math.max(0, straighten * 1.7 - (1 - u) * 0.7));
    const e = local < 0.5 ? 2 * local * local : 1 - Math.pow(-2 * local + 2, 2) / 2;
    pts.push(`${(x + (lx - x) * e).toFixed(1)} ${(y + (h / 2 - y) * e).toFixed(1)}`);
  }
  return 'M' + pts.join(' L');
};

export const Scribble: React.FC<{
  w: number;
  h: number;
  draw: number;
  straighten: number;
  width?: number;
  loops?: number;
  style?: React.CSSProperties;
  opacity?: number;
}> = ({w, h, draw, straighten, width = 9, loops = 7, style, opacity = 1}) => (
  <svg width={w} height={h} style={{overflow: 'visible', ...style}}>
    <path
      d={scribblePath(w, h, straighten, loops)}
      fill="none"
      stroke={C.ink}
      strokeWidth={width}
      strokeLinecap="round"
      strokeLinejoin="round"
      pathLength={1}
      strokeDasharray="1 1"
      strokeDashoffset={1 - draw}
      opacity={opacity}
    />
  </svg>
);

// A red pen zig-zag strike through a word, drawn on.
export const Strike: React.FC<{draw: number}> = ({draw}) => (
  <svg
    viewBox="0 0 100 20"
    preserveAspectRatio="none"
    style={{position: 'absolute', left: '-3%', width: '106%', top: '38%', height: '30%', overflow: 'visible', clipPath: `inset(-200% ${(1 - draw) * 100}% -200% -10%)`}}
  >
    <path
      d="M0 12 L8 6 L16 14 L26 5 L36 14 L47 5 L58 14 L69 5 L80 14 L90 6 L100 11"
      fill="none"
      stroke={C.red}
      strokeWidth={S.border * 1.2}
      vectorEffect="non-scaling-stroke"
      strokeLinecap="round"
      strokeLinejoin="round"
    />
  </svg>
);

// A red pen underline, drawn on.
export const Underline: React.FC<{draw: number}> = ({draw}) => (
  <svg
    viewBox="0 0 100 10"
    preserveAspectRatio="none"
    style={{position: 'absolute', left: 0, width: '100%', bottom: '-6%', height: '18%', overflow: 'visible', clipPath: `inset(-200% ${(1 - draw) * 100}% -200% -10%)`}}
  >
    <path
      d="M1 6 C 25 3, 55 8, 99 4"
      fill="none"
      stroke={C.red}
      strokeWidth={S.border * 1.1}
      vectorEffect="non-scaling-stroke"
      strokeLinecap="round"
    />
  </svg>
);

// Spoken words in handwriting. segments: text, optional strike/underline start frames.
export type HandSeg = {t: string; strike?: number; underline?: number};
export const HandLine: React.FC<{
  segs: HandSeg[];
  start: number;
  end?: number;
  size: number;
  align?: 'left' | 'center';
  color?: string;
}> = ({segs, start, end = 1e9, size, align = 'center', color = C.ink}) => {
  const f = useCurrentFrame();
  const {fps} = useVideoConfig();
  const text = segs.map((s) => s.t).join(' ');
  const writeDur = Math.max(18, text.length * 1.8);
  const p = ramp(f, start, start + writeDur);
  const lift = spring({frame: f - start, fps, config: {damping: 200}, durationInFrames: 40});
  const out = ramp(f, end - 20, end);
  return (
    <div
      style={{
        textAlign: align,
        opacity: 1 - out,
        transform: `translateY(${(1 - lift) * 40 - out * 50}px)`,
      }}
    >
      <div
        style={{
          display: 'inline-block',
          fontFamily: FONT.hand,
          fontSize: size,
          fontWeight: 700,
          color,
          lineHeight: 1.25,
          whiteSpace: 'pre',
          clipPath: `inset(-30% ${(1 - p) * 106 - 6}% -40% -3%)`,
        }}
      >
        {segs.map((s, i) => (
          <React.Fragment key={i}>
            {i > 0 ? ' ' : ''}
            <span style={{position: 'relative', display: 'inline-block'}}>
              {s.t}
              {s.strike !== undefined ? <Strike draw={ramp(f, s.strike, s.strike + 14)} /> : null}
              {s.underline !== undefined ? <Underline draw={ramp(f, s.underline, s.underline + 16)} /> : null}
            </span>
          </React.Fragment>
        ))}
      </div>
    </div>
  );
};

// Text being typed into a field, with the red caret.
export const Typed: React.FC<{
  text: string;
  start: number;
  perChar?: number;
  size: number;
  caret?: boolean;
  style?: React.CSSProperties;
}> = ({text, start, perChar = 2.6, size, caret = true, style}) => {
  const f = useCurrentFrame();
  const chars = Array.from(text);
  const n = Math.max(0, Math.min(chars.length, Math.floor((f - start) / perChar)));
  return (
    <span style={{fontFamily: FONT.body, fontSize: size, color: C.ink, whiteSpace: 'pre', ...style}}>
      {chars.slice(0, n).join('')}
      {caret ? <Caret h={size * 1.05} w={Math.max(5, size * 0.075)} style={{marginLeft: 4}} /> : null}
    </span>
  );
};

// Something pops in on a bouncy spring, with three short ink "pop" strokes around it.
export const Pop: React.FC<{at: number; children: React.ReactNode; size: number}> = ({at, children, size}) => {
  const f = useCurrentFrame();
  const {fps} = useVideoConfig();
  const s = spring({frame: f - at, fps, config: {damping: 9, stiffness: 160, mass: 0.7}});
  const burst = ramp(f, at + 2, at + 16);
  const fade = 1 - ramp(f, at + 16, at + 30);
  if (f < at) return null;
  return (
    <span style={{position: 'relative', display: 'inline-block', transform: `scale(${s})`, transformOrigin: '50% 60%'}}>
      {children}
      <svg
        style={{position: 'absolute', left: '50%', top: '50%', overflow: 'visible', opacity: fade}}
        width={1}
        height={1}
      >
        {[-60, -20, 25].map((a, i) => {
          const rad = (a * Math.PI) / 180;
          const r0 = size * 0.62;
          const r1 = r0 + size * 0.28 * burst;
          return (
            <line
              key={i}
              x1={Math.sin(rad) * r0}
              y1={-Math.cos(rad) * r0}
              x2={Math.sin(rad) * r1}
              y2={-Math.cos(rad) * r1}
              stroke={C.ink}
              strokeWidth={S.border}
              strokeLinecap="round"
            />
          );
        })}
      </svg>
    </span>
  );
};
