import React from 'react';
import {AbsoluteFill, useCurrentFrame} from 'remotion';
import {Caption, ramp, useLand} from '../components/base';
import {Untangle} from '../components/Untangle';

// 0-3 s: the Untangle mark scribbles on, boils, pulls straight into the red cursor. "say it messy."
export const S1Intro: React.FC = () => {
  const f = useCurrentFrame();
  const land = useLand();
  const draw = ramp(f, 4, 62);
  const boil = f > 62 && f < 92 ? 1 : 0;
  const straighten = ramp(f, 96, 146);
  const cursor = ramp(f, 56, 62);
  const size = land ? 560 : 760;
  return (
    <AbsoluteFill
      style={{
        alignItems: 'center',
        justifyContent: 'center',
        flexDirection: 'column',
        gap: land ? 10 : 40,
      }}
    >
      <Untangle size={size} draw={draw} straighten={straighten} boil={boil} cursor={cursor} blink={f > 150} />
      <Caption text="say it messy." start={30} size={land ? 120 : 132} />
    </AbsoluteFill>
  );
};
