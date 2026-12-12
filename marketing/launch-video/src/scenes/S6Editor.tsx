import React from 'react';
import {AbsoluteFill, spring, useCurrentFrame, useVideoConfig} from 'remotion';
import {SCREENS} from '../media';
import {Caption, useLand} from '../components/base';
import {Phone, phoneSize, PHONE_ASPECT} from '../components/devices';

// 24-27 s: bottom-row editor, real take (17pro-editor.mp4): the divider resize, then the
// S / L / XL / M key-height taps. The drag-and-drop part of the take is left out. "make it yours"
const ASPECT = PHONE_ASPECT;

export const S6Editor: React.FC = () => {
  const f = useCurrentFrame();
  const {fps} = useVideoConfig();
  const land = useLand();
  const screenW = land ? 980 / ASPECT : 700;
  const screenH = screenW * ASPECT;
  const {w: pw, h: ph} = phoneSize(screenW, screenH);
  const px = land ? 330 : (1080 - pw) / 2;
  const py0 = land ? (1080 - ph) / 2 : 1920 - ph - 30;
  const enter = spring({frame: f, fps, config: {damping: 200}, durationInFrames: 44});
  const py = py0 + (1 - enter) * 500;
  return (
    <AbsoluteFill>
      <Phone x={px} y={py} screenW={screenW} screenH={screenH} source={SCREENS.editor} />
      <div style={{position: 'absolute', left: land ? 960 : 0, top: land ? 460 : 110, width: land ? 900 : 1080}}>
        <Caption text="make it yours" start={14} size={land ? 110 : 120} align={land ? 'left' : 'center'} />
      </div>
    </AbsoluteFill>
  );
};
