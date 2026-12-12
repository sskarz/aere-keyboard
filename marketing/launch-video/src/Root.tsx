import React from 'react';
import {Composition} from 'remotion';
import {AereLaunch} from './Video';
import {FPS, TOTAL} from './theme';

export const Root: React.FC = () => (
  <>
    <Composition id="Vertical" component={AereLaunch} durationInFrames={TOTAL} fps={FPS} width={1080} height={1920} />
    <Composition id="Landscape" component={AereLaunch} durationInFrames={TOTAL} fps={FPS} width={1920} height={1080} />
  </>
);
