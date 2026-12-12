import React from 'react';
import {C, S} from '../theme';

// Seeded, smooth 1D noise: a few sines with seed-derived phases. Stable per seed, so lines never shimmer.
export const noise = (seed: number, t: number) => {
  const a = Math.sin(seed * 12.9898) * 43758.5453;
  const p1 = (a - Math.floor(a)) * Math.PI * 2;
  const p2 = p1 * 1.7 + 1.3;
  const p3 = p1 * 2.3 + 4.1;
  return (
    Math.sin(t * 2.1 + p1) * 0.55 + Math.sin(t * 4.7 + p2) * 0.3 + Math.sin(t * 9.3 + p3) * 0.15
  );
};

// A rounded rectangle traced by hand: points along the perimeter, nudged along the normal by noise.
export const wobblyRoundRect = (
  w: number,
  h: number,
  r: number,
  seed = 1,
  amp = 1.6,
  x0 = 0,
  y0 = 0,
) => {
  r = Math.min(r, w / 2, h / 2);
  const pts: [number, number][] = [];
  const step = 10;
  const seg = (ax: number, ay: number, bx: number, by: number) => {
    const len = Math.hypot(bx - ax, by - ay);
    const n = Math.max(1, Math.round(len / step));
    for (let i = 0; i < n; i++) pts.push([ax + ((bx - ax) * i) / n, ay + ((by - ay) * i) / n]);
  };
  const arc = (cx: number, cy: number, a0: number) => {
    const n = Math.max(4, Math.round((r * Math.PI) / 2 / step));
    for (let i = 0; i < n; i++) {
      const a = a0 + ((Math.PI / 2) * i) / n;
      pts.push([cx + Math.cos(a) * r, cy + Math.sin(a) * r]);
    }
  };
  seg(r, 0, w - r, 0);
  arc(w - r, r, -Math.PI / 2);
  seg(w, r, w, h - r);
  arc(w - r, h - r, 0);
  seg(w - r, h, r, h);
  arc(r, h - r, Math.PI / 2);
  seg(0, h - r, 0, r);
  arc(r, r, Math.PI);
  const total = pts.length;
  const cx = w / 2;
  const cy = h / 2;
  const out = pts.map(([x, y], i) => {
    const t = (i / total) * Math.PI * 2 * 3;
    const dx = x - cx;
    const dy = y - cy;
    const d = Math.hypot(dx, dy) || 1;
    const o = noise(seed, t) * amp;
    return [x0 + x + (dx / d) * o, y0 + y + (dy / d) * o];
  });
  // The pen overshoots slightly where it closes, like a real hand-drawn box.
  const [fx, fy] = out[0];
  return (
    'M' +
    out.map(([x, y]) => `${x.toFixed(1)} ${y.toFixed(1)}`).join(' L') +
    ` L${(fx + 6).toFixed(1)} ${(fy + 0.8).toFixed(1)}`
  );
};

// Global checkerboard pattern ids (defined once in <GlobalDefs/>).
export const CHECKER = 'aere-checker';
export const CHECKER_FAINT = 'aere-checker-faint';

export const GlobalDefs: React.FC = () => {
  const c = S.checker;
  return (
    <svg width={0} height={0} style={{position: 'absolute'}}>
      <defs>
        <pattern id={CHECKER} width={c * 2} height={c * 2} patternUnits="userSpaceOnUse">
          <rect x={0} y={0} width={c} height={c} fill={C.ink} />
          <rect x={c} y={c} width={c} height={c} fill={C.ink} />
        </pattern>
        <pattern id={CHECKER_FAINT} width={c * 2} height={c * 2} patternUnits="userSpaceOnUse">
          <rect x={0} y={0} width={c} height={c} fill={C.ink2} />
          <rect x={c} y={c} width={c} height={c} fill={C.ink2} />
        </pattern>
      </defs>
    </svg>
  );
};

type BoxProps = {
  width: number;
  height: number;
  radius?: number;
  seed?: number;
  fill?: string;
  stroke?: string;
  strokeWidth?: number;
  shadow?: number | false;
  amp?: number;
  /** 0..1: draw the border on with stroke-dashoffset */
  draw?: number;
  style?: React.CSSProperties;
  children?: React.ReactNode;
};

// Card / frame: hand-drawn 2 px ink border (scaled), paper fill, hard checkerboard shadow down-right.
export const SketchBox: React.FC<BoxProps> = ({
  width,
  height,
  radius = 28,
  seed = 1,
  fill = C.card,
  stroke = C.ink,
  strokeWidth = S.border,
  shadow = S.shadow,
  amp = 1.6,
  draw = 1,
  style,
  children,
}) => {
  const d = wobblyRoundRect(width, height, radius, seed, amp);
  const pad = 30;
  return (
    <div style={{position: 'absolute', width, height, ...style}}>
      <svg
        width={width + pad * 2}
        height={height + pad * 2}
        viewBox={`${-pad} ${-pad} ${width + pad * 2} ${height + pad * 2}`}
        style={{position: 'absolute', left: -pad, top: -pad, overflow: 'visible'}}
      >
        {shadow ? (
          <path
            d={wobblyRoundRect(width, height, radius, seed + 7, amp, shadow, shadow)}
            fill={`url(#${CHECKER})`}
            opacity={draw}
          />
        ) : null}
        <path d={d} fill={fill} opacity={Math.min(1, draw * 1.5)} />
        <path
          d={d}
          fill="none"
          stroke={stroke}
          strokeWidth={strokeWidth}
          strokeLinecap="round"
          strokeLinejoin="round"
          pathLength={1}
          strokeDasharray="1 1"
          strokeDashoffset={1 - draw}
        />
      </svg>
      <div style={{position: 'absolute', inset: 0}}>{children}</div>
    </div>
  );
};

// A hand-drawn line (slight wobble), drawn on with stroke-dashoffset.
export const InkLine: React.FC<{
  x1: number;
  y1: number;
  x2: number;
  y2: number;
  draw?: number;
  color?: string;
  width?: number;
  seed?: number;
  amp?: number;
}> = ({x1, y1, x2, y2, draw = 1, color = C.ink, width = S.border, seed = 3, amp = 2}) => {
  const n = 24;
  const len = Math.hypot(x2 - x1, y2 - y1) || 1;
  const nx = -(y2 - y1) / len;
  const ny = (x2 - x1) / len;
  const pts = Array.from({length: n + 1}, (_, i) => {
    const t = i / n;
    const o = noise(seed, t * 6) * amp * Math.sin(Math.PI * t);
    return `${(x1 + (x2 - x1) * t + nx * o).toFixed(1)} ${(y1 + (y2 - y1) * t + ny * o).toFixed(1)}`;
  });
  return (
    <path
      d={'M' + pts.join(' L')}
      fill="none"
      stroke={color}
      strokeWidth={width}
      strokeLinecap="round"
      pathLength={1}
      strokeDasharray="1 1"
      strokeDashoffset={1 - draw}
    />
  );
};

// Absolutely positioned full-frame SVG layer for ink drawn over everything.
export const InkLayer: React.FC<{children: React.ReactNode}> = ({children}) => (
  <svg style={{position: 'absolute', inset: 0, width: '100%', height: '100%', overflow: 'visible'}}>
    {children}
  </svg>
);
