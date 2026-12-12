import React from 'react';
import {C, S} from '../theme';
import type {ScreenSource} from '../media';
import {Sequence} from 'remotion';
import {DeviceScreen} from './base';
import {SketchBox, wobblyRoundRect, CHECKER} from './sketch';

// Our own drawn iPhone 17 Pro: rounded body, ink border, checker shadow, screen inset. No Apple chrome.
// Real proportions: screen 402 x 874 pt (1206 x 2622 px), screen corner radius ~55 pt, thin bezel.
// (The Dynamic Island is in the recordings themselves.)
export const PHONE_ASPECT = 2622 / 1206;
export const phoneBezel = (screenW: number) => Math.round(screenW * 0.036);
export const phoneScreenRadius = (screenW: number) => (screenW * 55) / 402;
export const phoneSize = (screenW: number, screenH: number) => ({
  w: screenW + phoneBezel(screenW) * 2,
  h: screenH + phoneBezel(screenW) * 2,
});

export const Phone: React.FC<{
  x: number;
  y: number;
  screenW: number;
  screenH: number;
  source?: ScreenSource;
  /** Instead of one source: any node (e.g. several Sequences of DeviceScreen), clipped to the glass. */
  screen?: React.ReactNode;
  style?: React.CSSProperties;
  children?: React.ReactNode; // overlay in screen coordinates
}> = ({x, y, screenW, screenH, source, screen, style, children}) => {
  const {w, h} = phoneSize(screenW, screenH);
  const PHONE_BEZEL = phoneBezel(screenW);
  const r = phoneScreenRadius(screenW) + PHONE_BEZEL;
  return (
    <div style={{position: 'absolute', left: x, top: y, width: w, height: h, ...style}}>
      {/* side buttons, drawn as short ink strokes */}
      <svg style={{position: 'absolute', left: 0, top: 0, overflow: 'visible'}} width={w} height={h}>
        {[
          [-1, 0.2, 0.05],
          [-1, 0.29, 0.08],
          [-1, 0.39, 0.08],
          [1, 0.3, 0.12],
        ].map(([side, t, l], i) => {
          const xx = side < 0 ? -S.border * 0.9 : w + S.border * 0.9;
          return (
            <line
              key={i}
              x1={xx}
              x2={xx}
              y1={h * t}
              y2={h * (t + l)}
              stroke={C.ink}
              strokeWidth={S.border * 1.4}
              strokeLinecap="round"
            />
          );
        })}
      </svg>
      <SketchBox width={w} height={h} radius={r} seed={11} fill={C.card} amp={1.4}>
        <div
          style={{
            position: 'absolute',
            left: PHONE_BEZEL,
            top: PHONE_BEZEL,
            width: screenW,
            height: screenH,
            borderRadius: r - PHONE_BEZEL,
            overflow: 'hidden',
            background: '#fff',
          }}
        >
          {screen ?? (source ? <DeviceScreen source={source} width={screenW} height={screenH} /> : null)}
        </div>
        {/* thin inner ink line around the glass */}
        <svg
          style={{position: 'absolute', left: PHONE_BEZEL, top: PHONE_BEZEL, overflow: 'visible'}}
          width={screenW}
          height={screenH}
        >
          <path
            d={wobblyRoundRect(screenW, screenH, r - PHONE_BEZEL, 5, 0.8)}
            fill="none"
            stroke={C.ink}
            strokeWidth={2.5}
          />
        </svg>
        <div
          style={{
            position: 'absolute',
            left: PHONE_BEZEL,
            top: PHONE_BEZEL,
            width: screenW,
            height: screenH,
          }}
        >
          {children}
        </div>
      </SketchBox>
    </div>
  );
};

// Our own drawn iPhone Duo, real proportions from the recordings: inner screen 2852 x 2006 (one
// continuous landscape screen across both halves), cover screen 1398 x 2034 (back of the LEFT half).
// unfold 0 = closed (cover showing), 1 = open flat. Opens like a book: the left half (carrying the
// cover screen on its back) swings out to the left on rotateY around the hinge at its right edge, while
// the right half stays put. As it lands flat the two halves merge into ONE seamless panel with one
// continuous screen (no seam, no divider).
export const DUO_INNER_ASPECT = 2006 / 2852; // h / w
export const DUO_COVER_ASPECT = 1398 / 2034; // w / h
export const duoGeo = (innerW: number) => {
  const b = Math.round(innerW * 0.018);
  const innerH = innerW * DUO_INNER_ASPECT;
  const sW = (innerW - 2 * b) / 2; // each half's glass while folding
  const pw = sW + 2 * b;
  const ph = innerH + 2 * b;
  const rS = sW * 0.09;
  return {b, innerW, innerH, sW, pw, ph, rS, w: pw * 2, h: ph};
};

export const Duo: React.FC<{
  /** centre of the unfolded device */
  cx: number;
  cy: number;
  innerW: number; // width of the continuous inner screen when open
  unfold: number;
  cover: ScreenSource;
  inner: ScreenSource;
  closedScale?: number;
  /** local frame at which the inner screen's source starts playing */
  innerFrom?: number;
}> = ({cx, cy, innerW, unfold, cover, inner, closedScale = 1.3, innerFrom = 0}) => {
  const g = duoGeo(innerW);
  const {b, sW, pw, ph, rS} = g;
  // +180 = folded over the right half (back/cover facing the viewer), 0 = flat on the left.
  // Mid-way (+90) the panel stands out toward the viewer, like a book cover being opened.
  const angle = 180 * (1 - unfold);
  const scale = closedScale + (1 - closedScale) * unfold;
  // Closed, the device is the right half: shift it so it sits at the centre; drifts to the open centre.
  const shift = (-pw / 2) * (1 - unfold);
  const merged = Math.min(1, Math.max(0, (unfold - 0.9) / 0.1));
  const media = (left: number) => ({width: g.innerW, height: g.innerH, left, top: 0});
  const face: React.CSSProperties = {
    position: 'absolute',
    inset: 0,
    backfaceVisibility: 'hidden',
    WebkitBackfaceVisibility: 'hidden',
  };
  const innerScreen = (left: number, w: number) => (
    <Sequence from={innerFrom} layout="none">
      <DeviceScreen source={inner} width={w} height={g.innerH} radius={rS} media={media(left)} style={{left: b, top: b}} />
    </Sequence>
  );
  const coverH = g.innerH;
  const coverW = Math.min(sW, coverH * DUO_COVER_ASPECT);
  return (
    <div
      style={{
        position: 'absolute',
        left: cx - pw,
        top: cy - ph / 2,
        width: pw * 2,
        height: ph,
        perspective: 3200,
        transform: `translateX(${shift}px) scale(${scale})`,
        transformOrigin: `${pw * 1.5}px 50%`, // centre of the right half (the closed device)
      }}
    >
      {merged < 1 ? (
        <div style={{position: 'absolute', inset: 0, transformStyle: 'preserve-3d'}}>
          {/* right half (stays put) */}
          <div style={{position: 'absolute', left: pw, top: 0, width: pw, height: ph, transform: 'translateZ(-1px)'}}>
            <SketchBox width={pw} height={ph} radius={rS + b} seed={21} fill={C.card} shadow={unfold > 0.5 ? S.shadow : false}>
              {innerScreen(-pw, sW)}
            </SketchBox>
          </div>
          {/* left half on the hinge (its right edge) */}
          <div
            style={{
              position: 'absolute',
              left: 0,
              top: 0,
              width: pw,
              height: ph,
              transformStyle: 'preserve-3d',
              transformOrigin: '100% 50%',
              transform: `translateZ(1px) rotateY(${angle}deg)`,
            }}
          >
            <div style={face}>
              <SketchBox width={pw} height={ph} radius={rS + b} seed={22} fill={C.card} shadow={unfold > 0.5 ? S.shadow : false}>
                {innerScreen(0, sW)}
              </SketchBox>
            </div>
            {/* back of the left half = the cover screen (reads correctly once folded over) */}
            <div style={{...face, transform: 'rotateY(180deg)'}}>
              <SketchBox width={pw} height={ph} radius={rS + b} seed={23} fill={C.card} shadow={unfold < 0.5 ? S.shadow : false}>
                <DeviceScreen
                  source={cover}
                  width={coverW}
                  height={coverH}
                  radius={rS}
                  style={{left: b + (sW - coverW) / 2, top: b}}
                />
              </SketchBox>
            </div>
          </div>
        </div>
      ) : null}
      {/* open flat: one panel, one continuous screen */}
      {merged > 0 ? (
        <div style={{position: 'absolute', inset: 0, opacity: merged}}>
          <SketchBox width={pw * 2} height={ph} radius={rS + b} seed={24} fill={C.card}>
            {innerScreen(0, g.innerW)}
          </SketchBox>
        </div>
      ) : null}
    </div>
  );
};
