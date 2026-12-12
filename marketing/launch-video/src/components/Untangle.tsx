import React from 'react';
import {useCurrentFrame} from 'remotion';
import {C} from '../theme';
import {UNTANGLE_POINTS} from '../untanglePoints';
import {noise} from './sketch';

// The Untangle mark, animated. Geometry is the brand's own ink path (logo-mark.svg, 1024 grid).
// draw: 0..1 the pen draws the scribble; straighten: 0..1 the loops are pulled into one line;
// boil: hand-drawn line boil (seeded, 8 fps); cursor: show the red cursor (blinks).
const LINE_Y = 512;
const END_X = 740;
const arc = (() => {
  const s = [0];
  for (let i = 1; i < UNTANGLE_POINTS.length; i++) {
    const [ax, ay] = UNTANGLE_POINTS[i - 1];
    const [bx, by] = UNTANGLE_POINTS[i];
    s.push(s[i - 1] + Math.hypot(bx - ax, by - ay));
  }
  return s.map((v) => v / s[s.length - 1]);
})();
const START_X = 200;

export const untanglePath = (straighten: number, boil: number, frame: number, dx = 0, dy = 0) => {
  const bseed = Math.floor(frame / 7.5);
  // ease each point with a lag along the line so the loops unwind from the cursor end backwards
  const pts = UNTANGLE_POINTS.map(([x, y], i) => {
    const s = arc[i];
    const local = Math.min(1, Math.max(0, straighten * 1.6 - (1 - s) * 0.6));
    const e = local < 0.5 ? 2 * local * local : 1 - Math.pow(-2 * local + 2, 2) / 2;
    const tx = START_X + s * (END_X - START_X);
    const bx = boil ? noise(bseed + i * 0.13, i * 0.4) * 5 * boil : 0;
    const by = boil ? noise(bseed * 3.1 + i * 0.17, i * 0.5) * 5 * boil : 0;
    return [x + (tx - x) * e + bx + dx, y + (LINE_Y - y) * e + by + dy];
  });
  return 'M' + pts.map(([x, y]) => `${x.toFixed(1)} ${y.toFixed(1)}`).join(' L');
};

export const Untangle: React.FC<{
  size: number;
  draw: number;
  straighten: number;
  boil?: number;
  cursor: number; // 0..1 opacity of the cursor
  blink?: boolean;
  style?: React.CSSProperties;
  shadow?: number; // 0..1
}> = ({size, draw, straighten, boil = 0, cursor, blink = true, style, shadow = 1}) => {
  const f = useCurrentFrame();
  const on = !blink || f % 52 < 30;
  const id = 'untangle-ck';
  return (
    <svg width={size} height={size} viewBox="147 153 721 721" style={{overflow: 'visible', ...style}}>
      <defs>
        <pattern id={id} width={16} height={16} patternUnits="userSpaceOnUse">
          <rect width={8} height={8} fill={C.ink} />
          <rect x={8} y={8} width={8} height={8} fill={C.ink} />
        </pattern>
      </defs>
      <path
        d={untanglePath(straighten, boil, f, 28, 28)}
        fill="none"
        stroke={`url(#${id})`}
        strokeWidth={50}
        strokeLinecap="round"
        strokeLinejoin="round"
        pathLength={1}
        strokeDasharray="1 1"
        strokeDashoffset={1 - draw}
        opacity={shadow}
      />
      <path
        d={untanglePath(straighten, boil, f)}
        fill="none"
        stroke={C.ink}
        strokeWidth={50}
        strokeLinecap="round"
        strokeLinejoin="round"
        pathLength={1}
        strokeDasharray="1 1"
        strokeDashoffset={1 - draw}
      />
      <g opacity={cursor * (on ? 1 : 0)}>
        <rect x={788} y={370} width={56} height={340} fill={`url(#${id})`} opacity={shadow} />
        <rect x={760} y={342} width={56} height={340} fill={C.red} />
      </g>
    </svg>
  );
};
