import React from 'react';
import {AbsoluteFill, Img, spring, staticFile, useCurrentFrame, useVideoConfig} from 'remotion';
import {C, FONT} from '../theme';
import {Heading, WriteIn, ramp, useLand} from '../components/base';
import {SketchBox} from '../components/sketch';

// 32-35 s: logo + wordmark, "nothing leaves your iphone.", "free on testflight", small thanks.
export const S8Outro: React.FC = () => {
  const f = useCurrentFrame();
  const {fps} = useVideoConfig();
  const land = useLand();
  const wmW = land ? 720 : 860;
  const wmH = (wmW * 531) / 1870.6;
  const stamp = spring({frame: f - 52, fps, config: {damping: 11, stiffness: 150}});
  const stampW = land ? 560 : 640;
  const stampH = land ? 116 : 130;
  return (
    <AbsoluteFill style={{alignItems: 'center', justifyContent: 'center', flexDirection: 'column'}}>
      <WriteIn progress={ramp(f, 2, 40)}>
        <Img src={staticFile('brand/wordmark.svg')} style={{width: wmW, height: wmH, display: 'block'}} />
      </WriteIn>
      <div style={{height: land ? 56 : 110}} />
      <WriteIn progress={ramp(f, 26, 58)}>
        <Heading size={land ? 96 : 104} style={{textAlign: 'center', whiteSpace: 'pre'}}>
          {land ? 'nothing leaves your iphone.' : 'nothing leaves\nyour iphone.'}
        </Heading>
      </WriteIn>
      <div style={{height: land ? 64 : 110}} />
      <div style={{width: stampW, height: stampH, position: 'relative', transform: `scale(${stamp}) rotate(-2deg)`}}>
        <SketchBox width={stampW} height={stampH} radius={stampH / 2} seed={101}>
          <div
            style={{
              position: 'absolute',
              inset: 0,
              display: 'flex',
              alignItems: 'center',
              justifyContent: 'center',
              fontFamily: FONT.body,
              fontWeight: 700,
              fontSize: land ? 56 : 62,
              color: C.ink,
            }}
          >
            free on testflight
          </div>
        </SketchBox>
      </div>
      <div
        style={{
          position: 'absolute',
          bottom: land ? 70 : 150,
          fontFamily: FONT.hand,
          fontWeight: 700,
          fontSize: land ? 46 : 54,
          color: C.ink2,
          opacity: ramp(f, 80, 100),
        }}
      >
        thanks hex & raycast
      </div>
    </AbsoluteFill>
  );
};
