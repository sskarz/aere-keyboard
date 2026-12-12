// Aere brand tokens (website/DESIGN.md, light theme).
export const C = {
  paper: '#F7F5EF',
  card: '#FFFDF8',
  ink: '#151515',
  ink2: '#5B5953',
  faint: '#BDB9AF',
  dots: '#D9D5CB',
  red: '#C92A2A', // cursor, strikes, underlines only
};

export const FONT = {
  serif: "'AereSerif', 'New York', ui-serif, Georgia, serif", // bold italic headings
  body: "'AereRounded', ui-rounded, system-ui, sans-serif",
  hand: "'AereHand', 'AereHand2', Noteworthy, 'Bradley Hand', cursive",
};

export const FPS = 60;

// The brand's 18 px dot grid / 2 px border / 5 px shadow are CSS-pixel sizes for a phone page.
// The video is ~2.5x a phone's CSS pixels when watched full screen, so we scale them up so they
// still read as the same object on a phone.
export const S = {
  dot: 36,
  dotR: 2.4,
  border: 5,
  shadow: 12,
  checker: 3,
};

// Scene timing in frames at 60 fps (global). ~35 s total.
export const T = {
  s1: {from: 0, dur: 180}, // 0-3 s   untangle mark, "say it messy."
  story: {from: 180, dur: 840}, // 3-17 s phone: dictation (2), styles (3), symbols (4)
  s5: {from: 1020, dur: 420}, // 17-24 s duo fold
  s6: {from: 1440, dur: 180}, // 24-27 s bottom row editor
  s7: {from: 1620, dur: 360}, // 27-33 s benchmarks, 120 f per card
  s8: {from: 1980, dur: 180}, // 33-36 s outro
};
export const TOTAL = 2160;

// Inside the phone story (local frames).
export const STORY = {
  s2: 0, // dictation: 0-360
  s3: 360, // styles: 360-600
  s4: 600, // symbols: 600-840
};
export const DUO_INNER_START = 150; // local frame in scene 5 where the inner-screen clip starts
export const BENCH = [
  {
    headline: 'half the wrong\ncorrections of hex',
    headlineLand: 'half the wrong\ncorrections\nof hex',
    label: 'wrong corrections per 100 words',
    note: 'lower is better',
    unit: '',
    decimals: 1,
    values: {aere: 2.9, hex: 6.4, apple: 2.7},
  },
  {
    headline: '56% fewer\nkeystrokes',
    headlineLand: '56% fewer\nkeystrokes',
    label: 'keystrokes saved by predictions',
    note: 'higher is better',
    unit: '%',
    decimals: 0,
    values: {aere: 56, hex: 38, apple: 61},
  },
  {
    headline: '8.8% typing\nerror rate',
    headlineLand: '8.8% typing\nerror rate',
    label: 'typing error rate after autocorrect',
    note: 'lower is better',
    unit: '%',
    decimals: 1,
    values: {aere: 8.8, hex: 13.0, apple: 6.5},
  },
] as const;
