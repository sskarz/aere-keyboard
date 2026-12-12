import React from 'react';
import {AbsoluteFill, Audio, Sequence, interpolate, staticFile} from 'remotion';
import {T, TOTAL} from './theme';
import {AUDIO, SFX} from './media';
import {Envelope, Paper, useFonts} from './components/base';
import {GlobalDefs} from './components/sketch';
import {S1Intro} from './scenes/S1Intro';
import {PhoneStory} from './scenes/PhoneStory';
import {S5Duo} from './scenes/S5Duo';
import {S6Editor} from './scenes/S6Editor';
import {S7Bench} from './scenes/S7Bench';
import {S8Outro} from './scenes/S8Outro';

// One component for both cuts; every scene reads the aspect ratio (useLand) and lays itself out.
export const AereLaunch: React.FC = () => {
  useFonts();
  const scenes: [keyof typeof T, React.FC, number?, number?][] = [
    ['s1', S1Intro, 1, 18],
    ['story', PhoneStory, 1, 18],
    ['s5', S5Duo, 14, 18],
    ['s6', S6Editor, 14, 16],
    ['s7', S7Bench, 1, 1],
    ['s8', S8Outro, 14, 1],
  ];
  return (
    <AbsoluteFill>
      <Paper />
      <GlobalDefs />
      {scenes.map(([k, Comp, inF, outF]) => (
        <Sequence key={k} from={T[k].from} durationInFrames={T[k].dur} name={k}>
          <Envelope dur={T[k].dur} inF={inF} outF={outF}>
            <Comp />
          </Envelope>
        </Sequence>
      ))}
      {AUDIO.enabled ? (
        <>
          <Audio
            src={staticFile(AUDIO.music.src)}
            volume={(f) =>
              AUDIO.music.volume *
              interpolate(f, [0, AUDIO.music.fadeInFrames, TOTAL - AUDIO.music.fadeOutFrames, TOTAL], [0, 1, 1, 0], {
                extrapolateLeft: 'clamp',
                extrapolateRight: 'clamp',
              })
            }
          />
          {SFX.map((s, i) => (
            <Sequence key={i} from={Math.max(0, s.at)} layout="none">
              <Audio src={staticFile(s.src)} volume={s.volume} />
            </Sequence>
          ))}
        </>
      ) : null}
    </AbsoluteFill>
  );
};
