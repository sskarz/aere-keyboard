import React from 'react';
import {AbsoluteFill, Sequence, spring, useCurrentFrame, useVideoConfig} from 'remotion';
import {BENCH, C, FONT} from '../theme';
import {Heading, WriteIn, ramp, useLand, move} from '../components/base';
import {SketchBox, wobblyRoundRect, CHECKER} from '../components/sketch';

// 26-32 s: three benchmark cards, one at a time (120 f each). One big number counting up and three
// bars: aere (ink), hex and apple (faint). Values exactly from the storyboard; apple's better numbers
// are shown as they are.
export const CARD_FRAMES = 120;

const fmt = (v: number, d: number) => v.toFixed(d);

const OVERLAP = 14; // the next card slides in while this one slides out

const Card: React.FC<{i: number; dur: number}> = ({i, dur}) => {
  const f = useCurrentFrame();
  const {fps} = useVideoConfig();
  const land = useLand();
  const b = BENCH[i];
  const inS = spring({frame: f, fps, config: {damping: 200}, durationInFrames: 30});
  const out = ramp(f, dur - 18, dur, move);
  const count = ramp(f, 12, 62);
  const max = Math.max(b.values.aere, b.values.hex, b.values.apple) * 1.08;
  const rows: {name: string; v: number; ink: boolean}[] = [
    {name: 'aere', v: b.values.aere, ink: true},
    {name: 'hex', v: b.values.hex, ink: false},
    {name: 'apple', v: b.values.apple, ink: false},
  ];

  const cw = land ? 960 : 980;
  const ch = land ? 800 : 960;
  const cx = land ? 860 : 50;
  const cy = land ? 140 : 760;
  const pad = land ? 64 : 64;
  const labelW = 170;
  const valW = 150;
  const trackW = cw - pad * 2 - labelW - valW;
  const barH = land ? 62 : 70;
  const numSize = land ? 230 : 260;

  return (
    <AbsoluteFill
      style={{
        opacity: Math.min(inS, 1 - out),
        transform: `translateX(${(1 - inS) * 160 - out * 160}px)`,
      }}
    >
      {/* headline */}
      <div
        style={{
          position: 'absolute',
          left: land ? 110 : 60,
          top: land ? 300 : 250,
          width: land ? 700 : 960,
          textAlign: 'left',
        }}
      >
        <WriteIn progress={ramp(f, 4, 34)}>
          <Heading size={land ? 100 : 112}>
            {land ? b.headlineLand : b.headline}
          </Heading>
        </WriteIn>
      </div>

      <div style={{position: 'absolute', left: cx, top: cy}}>
        <SketchBox width={cw} height={ch} radius={44} seed={90 + i}>
          <div style={{position: 'absolute', left: pad, top: pad - 20, right: pad}}>
            <div
              style={{
                fontFamily: FONT.serif,
                fontStyle: 'italic',
                fontWeight: 700,
                fontSize: numSize,
                lineHeight: 1,
                color: C.ink,
                fontVariantNumeric: 'tabular-nums',
              }}
            >
              {fmt(b.values.aere * count, b.decimals)}
              {b.unit}
            </div>
            <div style={{fontFamily: FONT.body, fontSize: land ? 42 : 46, color: C.ink, marginTop: 6, fontWeight: 500}}>
              {b.label}
            </div>
            <div style={{fontFamily: FONT.body, fontSize: land ? 34 : 38, color: C.ink2, marginTop: 4}}>{b.note}</div>
          </div>

          <div style={{position: 'absolute', left: pad, right: pad, top: land ? 440 : 520}}>
            {rows.map((r, k) => {
              const grow = ramp(f, 16 + k * 8, 60 + k * 8, move);
              const w = Math.max(8, (r.v / max) * trackW * grow);
              return (
                <div key={r.name} style={{display: 'flex', alignItems: 'center', height: barH + (land ? 26 : 34)}}>
                  <div
                    style={{
                      width: labelW,
                      fontFamily: FONT.body,
                      fontSize: land ? 44 : 48,
                      fontWeight: r.ink ? 700 : 500,
                      color: r.ink ? C.ink : C.ink2,
                    }}
                  >
                    {r.name}
                  </div>
                  <div style={{width: trackW, height: barH, position: 'relative'}}>
                    <svg width={trackW} height={barH} style={{position: 'absolute', overflow: 'visible'}}>
                      {r.ink ? (
                        <>
                          <path d={wobblyRoundRect(w, barH, 14, 7 + k, 1, 7, 7)} fill={`url(#${CHECKER})`} />
                          <path d={wobblyRoundRect(w, barH, 14, 3 + k, 1)} fill={C.ink} />
                        </>
                      ) : (
                        <path d={wobblyRoundRect(w, barH, 14, 3 + k, 1)} fill={C.faint} opacity={0.75} />
                      )}
                    </svg>
                  </div>
                  <div
                    style={{
                      width: valW,
                      textAlign: 'right',
                      fontFamily: FONT.body,
                      fontSize: land ? 44 : 48,
                      fontWeight: r.ink ? 700 : 500,
                      color: r.ink ? C.ink : C.ink2,
                      fontVariantNumeric: 'tabular-nums',
                      opacity: ramp(f, 40 + k * 8, 56 + k * 8),
                    }}
                  >
                    {fmt(r.v, b.decimals)}
                    {b.unit}
                  </div>
                </div>
              );
            })}
          </div>
          <div
            style={{
              position: 'absolute',
              left: pad,
              bottom: land ? 36 : 44,
              fontFamily: FONT.body,
              fontSize: land ? 32 : 36,
              color: C.ink2,
            }}
          >
            ios simulator, same seeded taps
          </div>
        </SketchBox>
      </div>
    </AbsoluteFill>
  );
};

export const S7Bench: React.FC = () => (
  <AbsoluteFill>
    {BENCH.map((_, i) => (
      <Sequence key={i} from={i * CARD_FRAMES} durationInFrames={CARD_FRAMES + (i < BENCH.length - 1 ? OVERLAP : 0)}>
        <Card i={i} dur={CARD_FRAMES + (i < BENCH.length - 1 ? OVERLAP : 0)} />
      </Sequence>
    ))}
  </AbsoluteFill>
);
