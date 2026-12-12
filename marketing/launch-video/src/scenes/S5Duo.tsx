import React from 'react';
import {AbsoluteFill, spring, useCurrentFrame, useVideoConfig} from 'remotion';
import {SCREENS} from '../media';
import {Caption, camera, pushes, ramp, useLand, move} from '../components/base';
import {Duo, duoGeo} from '../components/devices';
import {DUO_INNER_START} from '../theme';

// 17-24 s: iPhone Duo closed (cover screen, full keyboard; duo-closed.mp4) -> hinge unfolds -> one
// continuous inner screen (duo-open.mp4): split keyboard, ink bar across. Then the camera pushes in
// on the keyboard + ink bar. "folded: full" -> "unfolded: split"
const BAR_Y = 0.645; // ink bar in duo-open.mp4 (fraction of the inner screen height)

export const S5Duo: React.FC = () => {
  const f = useCurrentFrame();
  const {fps} = useVideoConfig();
  const land = useLand();
  const innerW = land ? 1100 : 1000;
  const g = duoGeo(innerW);
  const cx = land ? 700 : 540;
  const cy = land ? 540 : 1080;
  const enter = spring({frame: f, fps, config: {damping: 200}, durationInFrames: 50});
  const unfold = ramp(f, 150, 230, move);
  const barY = cy - g.h / 2 + g.b + BAR_Y * g.innerH;
  const cam = camera(
    pushes(f, fps, [[250, 1e5]], 60),
    land ? 1.3 : 1.25,
    {x: cx, y: barY},
    land ? {x: 660, y: 530} : {x: 540, y: 1180},
  );
  const capSize = land ? 96 : 120;
  return (
    <AbsoluteFill>
      <div style={{position: 'absolute', inset: 0, ...cam.style}}>
        <div style={{position: 'absolute', inset: 0, transform: `translateY(${(1 - enter) * 600}px)`}}>
          <Duo
            cx={cx}
            cy={cy}
            innerW={innerW}
            unfold={unfold}
            cover={SCREENS.duoCover}
            inner={SCREENS.duoInner}
            closedScale={land ? 1.2 : 1.5}
            innerFrom={DUO_INNER_START}
          />
        </div>
      </div>
      <div
        style={{
          position: 'absolute',
          left: land ? 1480 : 0,
          top: land ? 400 : 190,
          width: land ? 430 : 1080,
        }}
      >
        <div style={{position: 'absolute', width: '100%'}}>
          <Caption text={land ? 'folded:\nfull' : 'folded: full'} start={30} end={160} size={capSize} align={land ? 'left' : 'center'} />
        </div>
        <div style={{position: 'absolute', width: '100%'}}>
          <Caption text={land ? 'unfolded:\nsplit' : 'unfolded: split'} start={226} end={440} size={capSize} align={land ? 'left' : 'center'} />
        </div>
      </div>
    </AbsoluteFill>
  );
};
