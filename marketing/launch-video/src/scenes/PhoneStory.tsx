import React from 'react';
import {AbsoluteFill, Sequence, spring, useCurrentFrame, useVideoConfig} from 'remotion';
import {C, FONT, S, STORY} from '../theme';
import {SCREENS, clipAt} from '../media';
import {Caption, DeviceScreen, camera, pushes, ramp, useLand} from '../components/base';
import {Phone, PHONE_ASPECT, phoneBezel, phoneSize} from '../components/devices';
import {SketchBox, InkLayer} from '../components/sketch';
import {HandLine, Pop, Typed, Underline} from '../components/ink';

// Scenes 2-4 share one phone so it never leaves the frame. The phone shows the REAL takes
// (public/footage), zoomed to the field + keyboard so the app is legible at phone size.
//  2 (0-360)   real dictation: mic, ink, check, untangle, "Dinner at six?" lands. Handwriting shows
//              what was said; caption "send it clean."
//  3 (360-600) composited (drawn card, not footage): the same sentence in Casual / Polished / Bullet List.
//  4 (600-840) real take: "no way, question mark, laughing emoji" -> "No way? 😂"

const FIELD_Y = 0.582; // Messages field centre in the 17 Pro recordings (fraction of screen height)
const FIELD_X0 = 0.205; // where "Dinner at six?" starts / ends (fractions of screen width)
const FIELD_X1 = 0.45;

const useGeo = () => {
  const land = useLand();
  const screenW = land ? 960 / PHONE_ASPECT : 600;
  const screenH = screenW * PHONE_ASPECT;
  const bz = phoneBezel(screenW);
  const {w, h} = phoneSize(screenW, screenH);
  const px = land ? 260 : (1080 - w) / 2;
  const py = land ? (1080 - h) / 2 : 520;
  const sx = px + bz;
  const fieldY = py + bz + FIELD_Y * screenH;
  return {
    land,
    screenW,
    screenH,
    px,
    py,
    w,
    h,
    fieldY,
    fieldX0: sx + FIELD_X0 * screenW,
    fieldX1: sx + FIELD_X1 * screenW,
    // camera push-in: the field moves to `to`, zoomed by `z`
    zoom: land ? {z: 1.75, to: {x: 560, y: 330}} : {z: 1.45, to: {x: 540, y: 930}},
    focus: {x: px + w / 2, y: fieldY},
    // composited style card (scene 3); vertical: over the field, landscape: right column
    card: land ? {x: 1070, y: 520, w: 800, h: 180} : {x: 50, y: 0, w: 980, h: 200},
    chip: land ? {x: 1080, y: 400} : {x: 70, y: 0},
    words: land ? {x: 1070, y: 300, w: 820} : {x: 30, y: 200, w: 1020},
    caption: land ? {x: 1070, y: 380, w: 820} : {x: 0, y: 330, w: 1080},
    textSize: land ? 68 : 80,
    handSize: land ? 80 : 100,
    capSize: land ? 100 : 120,
  };
};

const STYLES = [
  {name: 'casual', text: 'dinner at six?'},
  {name: 'polished', text: 'Dinner at six?'},
  {name: 'bullet list', text: '•  Dinner at six'},
];

export const PhoneStory: React.FC = () => {
  const f = useCurrentFrame();
  const {fps} = useVideoConfig();
  const g = useGeo();
  const align = g.land ? 'left' : 'center';

  const enter = spring({frame: f, fps, config: {damping: 200}, durationInFrames: 50});
  const dy = (1 - enter) * 500;

  // real moments, in local frames
  const s2Mic = STORY.s2 + clipAt(SCREENS.story, 2.6);
  const s2Check = STORY.s2 + clipAt(SCREENS.story, 9.4);
  const s2Lands = STORY.s2 + clipAt(SCREENS.story, 11.67);
  const s4Mic = STORY.s4 + clipAt(SCREENS.storySymbols, 2.55);
  const s4Lands = STORY.s4 + clipAt(SCREENS.storySymbols, 9.42);

  // ---- camera: push in for the untangle + landing (through scene 3), ease out, push in for the emoji ----
  const push = pushes(f, fps, [
    [s2Check - 50, STORY.s4 - 40],
    [s4Lands - 40, 1e5],
  ]);
  const cam = camera(push, g.zoom.z, g.focus, g.zoom.to);

  // ---- scene 3: style flips on a drawn card ----
  const s3 = f - STORY.s3;
  const flipAt = [0, 80, 160];
  let styleIdx = 0;
  if (s3 >= flipAt[1] + 8) styleIdx = 1;
  if (s3 >= flipAt[2] + 8) styleIdx = 2;
  const flipAngle = (() => {
    for (const a of flipAt.slice(1)) {
      if (s3 >= a && s3 < a + 16) {
        const t = (s3 - a) / 16;
        return t < 0.5 ? t * 2 * 90 : (1 - (t - 0.5) * 2) * 90;
      }
    }
    return 0;
  })();
  const inS3 = f >= STORY.s3 && f < STORY.s4;
  const cardDraw = ramp(f, STORY.s3, STORY.s3 + 24);
  const s3Out = ramp(f, STORY.s4 - 16, STORY.s4);
  const chipIn = spring({frame: s3 - 6, fps, config: {damping: 14, stiffness: 140}});

  let field: React.ReactNode = null;
  if (inS3) {
    const a = flipAt[styleIdx];
    const local = s3 - a;
    const cur = STYLES[styleIdx].text;
    const prev = STYLES[Math.max(0, styleIdx - 1)].text;
    if (styleIdx > 0 && local < 8) {
      const keep = Math.max(0, Math.round(Array.from(prev).length * (1 - (local + 8) / 16)));
      field = <Typed text={Array.from(prev).slice(0, keep).join('')} start={-1e5} size={g.textSize} />;
    } else if (styleIdx === 0) {
      field = <Typed text={cur} start={STORY.s3 + 14} perChar={1.6} size={g.textSize} />;
    } else {
      field = <Typed text={cur} start={STORY.s3 + a + 8} perChar={1.6} size={g.textSize} />;
    }
  }

  const fieldNow = cam.map(g.focus.x, g.fieldY);
  const card = g.land ? g.card : {...g.card, y: fieldNow.y - g.card.h / 2};
  const chip = g.land ? g.chip : {...g.chip, y: card.y - 132};
  // red underline under the real inserted text, once it lands (scene 2 and scene 4)
  const u2 = ramp(f, s2Lands + 8, s2Lands + 26) * (1 - ramp(f, STORY.s3 - 10, STORY.s3));
  const u4 = ramp(f, s4Lands + 8, s4Lands + 26);
  const fieldU = Math.max(u2, u4);
  const uo = g.screenW * 0.03;
  const uX1 = f >= STORY.s4 ? g.fieldX0 + (g.fieldX1 - g.fieldX0) * 0.92 : g.fieldX1;

  return (
    <AbsoluteFill>
      <div style={{position: 'absolute', inset: 0, ...cam.style}}>
      <Phone
        x={g.px}
        y={g.py + dy}
        screenW={g.screenW}
        screenH={g.screenH}
        screen={
          <>
            {(
              [
                [SCREENS.story, STORY.s2, STORY.s3],
                [SCREENS.storyStyles, STORY.s3, STORY.s4],
                [SCREENS.storySymbols, STORY.s4, 1e5],
              ] as const
            ).map(([src, a, b], i) => (
              <Sequence key={i} from={a} durationInFrames={Math.min(b, 1e5) - a} layout="none">
                <DeviceScreen source={src} width={g.screenW} height={g.screenH} />
              </Sequence>
            ))}
          </>
        }
      />

      {/* red pen underline under the real result in the field */}
      <InkLayer>
        <g style={{clipPath: `inset(-50px ${(1 - fieldU) * 100}% -50px 0)`}}>
          <path
            d={`M${g.fieldX0} ${g.fieldY + dy + uo} C ${g.fieldX0 + 30} ${g.fieldY + dy + uo - 3}, ${uX1 - 40} ${g.fieldY + dy + uo + 3}, ${uX1} ${g.fieldY + dy + uo - 1}`}
            fill="none"
            stroke={C.red}
            strokeWidth={S.border * 0.8}
            strokeLinecap="round"
            opacity={fieldU > 0 ? 1 : 0}
          />
        </g>
      </InkLayer>
      </div>

      {/* ---- scene 2: what was said, then the caption ---- */}
      <div style={{position: 'absolute', left: g.words.x, top: g.words.y, width: g.words.w}}>
        <HandLine
          segs={[{t: 'um so', strike: s2Check - 34}, {t: 'dinner at'}, {t: '5…', strike: s2Check - 24}]}
          start={s2Mic + 8}
          end={s2Check + 40}
          size={g.handSize}
          align={align}
        />
        <HandLine
          segs={[{t: 'nevermind,', strike: s2Check - 14}, {t: '6'}]}
          start={s2Mic + 70}
          end={s2Check + 46}
          size={g.handSize}
          align={align}
        />
      </div>
      <div style={{position: 'absolute', left: g.caption.x, top: g.caption.y, width: g.caption.w}}>
        <div style={{position: 'absolute', top: 0, width: '100%'}}>
          <Caption text="send it clean." start={s2Lands + 4} end={STORY.s3 + 2} size={g.capSize} align={align} />
        </div>
      </div>

      {/* ---- scene 3: composited style card ---- */}
      {inS3 ? (
        <>
          <div style={{position: 'absolute', left: card.x, top: card.y, opacity: 1 - s3Out}}>
            <SketchBox width={card.w} height={card.h} radius={card.h / 2.2} seed={31} draw={cardDraw}>
              <div style={{position: 'absolute', left: 48, right: 40, top: 0, bottom: 0, display: 'flex', alignItems: 'center'}}>
                {field}
              </div>
            </SketchBox>
          </div>
          <div
            style={{
              position: 'absolute',
              left: chip.x,
              top: chip.y,
              transform: `scale(${chipIn}) perspective(800px) rotateX(${flipAngle}deg)`,
              transformOrigin: '30% 50%',
              opacity: 1 - s3Out,
            }}
          >
            <ChipLabel
              text={STYLES[styleIdx].name}
              size={g.land ? 54 : 58}
              drawU={ramp(s3 - (styleIdx === 0 ? 16 : flipAt[styleIdx] + 8), 0, 18)}
            />
          </div>
          <div style={{position: 'absolute', left: g.caption.x, top: g.land ? 110 : 300, width: g.caption.w}}>
            <Caption text={'your voice,\nyour style'} start={STORY.s3 + 10} end={STORY.s4} size={g.capSize} align={align} />
          </div>
        </>
      ) : null}

      {/* ---- scene 4: spoken symbols, then the real result echoed big ---- */}
      {f >= STORY.s4 - 2 ? (
        <div style={{position: 'absolute', left: g.words.x, top: g.words.y + (g.land ? 20 : 0), width: g.words.w}}>
          <HandLine
            segs={[{t: 'no way'}, {t: 'question mark', underline: s4Mic + 40}]}
            start={s4Mic + 4}
            end={s4Lands + 4}
            size={g.handSize}
            align={align}
          />
          <HandLine
            segs={[{t: 'laughing emoji', underline: s4Mic + 80}]}
            start={s4Mic + 50}
            end={s4Lands + 4}
            size={g.handSize}
            align={align}
          />
          <div
            style={{
              position: 'absolute',
              top: g.land ? 40 : 130,
              width: '100%',
              textAlign: align,
              fontFamily: FONT.body,
              fontWeight: 600,
              fontSize: g.land ? 120 : 150,
              color: C.ink,
              whiteSpace: 'pre',
              opacity: ramp(f, s4Lands, s4Lands + 6),
            }}
          >
            {f >= s4Lands ? (
              <>
                <Pop at={s4Lands} size={150}>
                  <span>No way?</span>
                </Pop>{' '}
                <Pop at={s4Lands + 8} size={150}>
                  <span>😂</span>
                </Pop>
              </>
            ) : null}
          </div>
        </div>
      ) : null}
    </AbsoluteFill>
  );
};

const ChipLabel: React.FC<{text: string; size: number; drawU: number}> = ({text, size, drawU}) => {
  const w = text.length * size * 0.56 + size * 1.6;
  const h = size * 1.75;
  return (
    <div style={{position: 'relative', width: w, height: h}}>
      <SketchBox width={w} height={h} radius={h / 2} seed={text.length + 40} shadow={S.shadow * 0.7}>
        <div
          style={{
            position: 'absolute',
            inset: 0,
            display: 'flex',
            alignItems: 'center',
            justifyContent: 'center',
            fontFamily: FONT.body,
            fontWeight: 600,
            fontSize: size,
            color: C.ink,
          }}
        >
          <span style={{position: 'relative'}}>
            {text}
            <Underline draw={drawU} />
          </span>
        </div>
      </SketchBox>
    </div>
  );
};
