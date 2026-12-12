#!/usr/bin/env python3
"""Rebuild every synthesized sound in this folder with ffmpeg only.

    python3 make_audio.py            # writes the .wav files next to this script

Every sound is made from ffmpeg's aevalsrc (math expressions, plus its random()
for noise) and stock ffmpeg filters. No samples, no third-party audio. Each file
is peak-normalized to the target listed below (all well under -3 dBFS).
"""
import os
import re
import subprocess
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SR = 48000
PI2 = "2*PI"


def ffmpeg(args):
    subprocess.run(["ffmpeg", "-hide_banner", "-v", "error", "-y"] + args, check=True)


def peak_db(path):
    out = subprocess.run(
        ["ffmpeg", "-hide_banner", "-i", path, "-af", "astats=metadata=0", "-f", "null", "-"],
        capture_output=True, text=True).stderr
    peaks = re.findall(r"Peak level dB: (-?[\d.]+|-inf)", out)
    return max(float(p) for p in peaks)  # last one is "Overall", max is safe either way


def src(expr, dur, ch=1):
    """lavfi aevalsrc input; ch=2 duplicates the expression to both channels."""
    e = "|".join([expr] * ch) if ch > 1 else expr
    return ["-f", "lavfi", "-i", f"aevalsrc='{e}':s={SR}:d={dur}"]


def render(name, inputs, graph, target_peak_db, ch=1):
    """inputs: list of ffmpeg input arg lists; graph: filter_complex ending in [out]."""
    with tempfile.TemporaryDirectory() as tmp:
        raw = os.path.join(tmp, "raw.wav")
        args = []
        for i in inputs:
            args += i
        args += ["-filter_complex", graph, "-map", "[out]", "-ac", str(ch),
                 "-ar", str(SR), "-c:a", "pcm_s24le", raw]
        ffmpeg(args)
        gain = target_peak_db - peak_db(raw)
        dst = os.path.join(HERE, name)
        ffmpeg(["-i", raw, "-af", f"volume={gain:.3f}dB", "-ar", str(SR),
                "-c:a", "pcm_s24le", dst])
    print(f"{name}: peak {peak_db(dst):.2f} dBFS")


NOISE = "(2*random(0)-1)"  # white noise in [-1, 1]

# ---------------------------------------------------------------- SFX

def pen_scribble():
    # Pencil on paper: band-limited noise, amplitude-modulated into ~7 irregular
    # strokes, plus a quieter grainy layer. 0.6 s.
    d = 0.6
    strokes = (f"pow(0.5+0.5*sin({PI2}*7.3*t+0.9*sin({PI2}*2.3*t)),1.6)"
               f"*min(1,t/0.03)*min(1,({d}-t)/0.18)")
    a = src(f"{NOISE}*{strokes}", d)
    b = src(f"{NOISE}*0.35*{strokes}*(0.6+0.4*sin({PI2}*31*t))", d)
    g = ("[0]highpass=f=1500,lowpass=f=5200,equalizer=f=3400:t=q:w=1.2:g=4[a];"
         "[1]highpass=f=5500,lowpass=f=9000[b];"
         "[a][b]amix=inputs=2:normalize=0,afade=t=out:st=0.5:d=0.1[out]")
    render("sfx_pen_scribble.wav", [a, b], g, -9)


def tick():
    # Soft key tap: short sine body + a tiny filtered noise transient. 70 ms.
    e = f"0.6*sin({PI2}*1900*t)*exp(-t*150)+0.35*{NOISE}*exp(-t*500)"
    render("sfx_tick.wav", [src(e, 0.07)],
           "[0]highpass=f=300,lowpass=f=5500,afade=t=out:st=0.05:d=0.02[out]", -8)


def tone(f, t0, decay, h2=0.25, h3=0.06):
    u = f"(t-{t0})"
    return (f"gte(t,{t0})*min(1,{u}/0.004)*exp(-{u}*{decay})*("
            f"sin({PI2}*{f}*{u})+{h2}*sin({PI2}*{2*f}*{u})+{h3}*sin({PI2}*{3*f}*{u}))")


def done_chime():
    # Two-tone rising "done": G5 then C6, bell-ish sine with soft harmonics,
    # short room echo. 1.4 s.
    e = f"0.5*({tone(783.99, 0, 3.4)}+0.9*{tone(1046.50, 0.13, 3.0)})"
    render("sfx_done_chime.wav", [src(e, 1.4)],
           "[0]aecho=0.8:0.6:45|90|160:0.22|0.14|0.08,lowpass=f=7000,"
           "afade=t=out:st=1.15:d=0.25[out]", -6)


def pop():
    # Small bubbly pop: sine sweeping up 300 -> 950 Hz with a fast decay. 180 ms.
    e = (f"min(1,t/0.002)*exp(-t*28)*sin({PI2}*(950*t-650*(1-exp(-45*t))/45))"
         f"+0.15*{NOISE}*exp(-t*600)")
    render("sfx_pop.wav", [src(e, 0.18)],
           "[0]lowpass=f=5000,highpass=f=120,afade=t=out:st=0.14:d=0.04[out]", -6)


def whoosh():
    # Soft air whoosh: a low noise layer that swells, and a higher layer that
    # peaks later, so it reads as a sweep. 0.7 s.
    d = 0.7
    lo = src(f"{NOISE}*pow(sin(PI*t/{d}),2)", d)
    hi = src(f"{NOISE}*pow(sin(PI*min(1,max(0,(t-0.12)/0.5))),3)", d)
    g = ("[0]lowpass=f=700,lowpass=f=900,highpass=f=120[a];"
         "[1]bandpass=f=2400:width_type=q:w=0.8,lowpass=f=4500[b];"
         "[a][b]amix=inputs=2:weights=1 0.6:normalize=0[out]")
    render("sfx_whoosh.wav", [lo, hi], g, -8)


def hinge_click():
    # Duo hinge: quiet friction swish while it opens, then a soft "thunk + tick"
    # latch at 0.22 s and a smaller settle click 45 ms later. 0.45 s.
    sw = src(f"{NOISE}*0.25*pow(sin(PI*min(1,t/0.24)),2)*lt(t,0.24)", 0.45)
    t1, t2 = 0.22, 0.265

    def click(t0, k):
        u = f"(t-{t0})"
        return (f"{k}*gte(t,{t0})*(0.8*sin({PI2}*150*{u})*exp(-{u}*45)"
                f"+0.4*sin({PI2}*1350*{u})*exp(-{u}*130)+0.3*{NOISE}*exp(-{u}*350))")
    cl = src(f"{click(t1, 1)}+{click(t2, 0.4)}", 0.45)
    g = ("[0]bandpass=f=1800:width_type=q:w=0.7[a];"
         "[1]lowpass=f=6000[b];"
         "[a][b]amix=inputs=2:normalize=0,afade=t=out:st=0.38:d=0.07[out]")
    render("sfx_hinge_click.wav", [sw, cl], g, -6)


def count_ticks():
    # Single soft count tick (50 ms) and a 1.2 s run of 16 ticks rising in pitch
    # (1300 -> 1900 Hz) for numbers counting up.
    render("sfx_count_tick.wav",
           [src(f"sin({PI2}*1500*t)*exp(-t*160)", 0.05)],
           "[0]lowpass=f=4000[out]", -10)
    p = 0.075
    e = (f"st(1,mod(t,{p}));st(2,floor(t/{p}));"
         f"sin({PI2}*(1300+40*ld(2))*ld(1))*exp(-ld(1)*150)*(0.75+0.25*min(1,t/0.6))")
    render("sfx_count_ticks_run.wav", [src(e, 1.2)],
           "[0]lowpass=f=4500,afade=t=out:st=1.1:d=0.1[out]", -10)


# ---------------------------------------------------------------- music bed

# 96 BPM, one chord per bar (2.5 s). Loop Bbmaj7 - Fmaj7 - Am7 - Dm9; the last
# bar (32.5-36 s) is held on Fmaj7 so the bed resolves under the logo.
CHORDS = [  # pad voicing (Hz), bass root (Hz)
    ([174.61, 220.00, 261.63, 329.63], 87.31),   # Fmaj7
    ([220.00, 261.63, 329.63, 392.00], 110.00),  # Am7
    ([146.83, 174.61, 220.00, 329.63], 73.42),   # Dm9 (no 9 in the pad, E on top)
    ([233.08, 293.66, 349.23, 440.00], 116.54),  # Bbmaj7
]
BAR, LAST_BAR, DUR = 2.5, 13, 36


def sel(idx_expr, values):
    """Nested if() choosing values[idx] for idx in 0..n-1."""
    e = f"{values[-1]}"
    for i in range(len(values) - 2, -1, -1):
        e = f"if(eq({idx_expr},{i}),{values[i]},{e})"
    return e


# var 3 = bar index (clamped), var 4 = chord index, var 5 = time in bar, var 6 = bar length
BAR_VARS = (f"st(3,min(floor(t/{BAR}),{LAST_BAR}));st(4,mod(ld(3)+3,4));"
            f"st(5,t-{BAR}*ld(3));st(6,if(eq(ld(3),{LAST_BAR}),{DUR - BAR * LAST_BAR},{BAR}));")


def music_bed():
    # Pad: four chord tones, each a sine + soft 3rd harmonic + slightly detuned
    # twin, faded in/out within the bar (the reverb hides the seams).
    env = "min(1,ld(5)/0.6)*max(0,min(1,(ld(6)-ld(5))/0.7))"
    voices = []
    for v in range(4):
        f = sel("ld(4)", [c[0][v] for c in CHORDS])
        voices.append(f"(sin({PI2}*{f}*t)+0.6*sin({PI2}*{f}*1.004*t)+0.12*sin({PI2}*3*{f}*t))")
    pad = BAR_VARS + f"0.18*{env}*(" + "+".join(voices) + ")"

    # Marimba-ish arpeggio in eighth notes, chord tones an octave up, pattern
    # 0 1 2 3 2 1 2 1; fundamental + quick 4th-partial "knock". Enters at bar 2,
    # stops before the held final chord.
    e8 = BAR / 8
    pat = [0, 1, 2, 3, 2, 1, 2, 1]
    note = [[2 * c[0][pat[k]] for c in CHORDS] for k in range(8)]
    k_expr = f"mod(floor(t/{e8}),8)"
    freq = sel("ld(7)", [sel("ld(4)", note[k]) for k in range(8)])
    arp = (BAR_VARS + f"st(7,{k_expr});st(8,mod(t,{e8}));"
           f"gte(t,{BAR})*lt(t,{BAR * LAST_BAR})*(0.8+0.2*eq(mod(ld(7),2),0))*"
           f"min(1,ld(8)/0.003)*exp(-ld(8)*9)*(sin({PI2}*{freq}*ld(8))"
           f"+0.15*exp(-ld(8)*40)*sin({PI2}*4*{freq}*ld(8)))")

    # Bass: chord root on beats 1 and 3, soft sine with a slow decay.
    half = BAR / 2
    root = sel("ld(4)", [c[1] for c in CHORDS])
    bass = (BAR_VARS + f"st(8,mod(t,{half}));"
            f"min(1,ld(8)/0.01)*exp(-ld(8)*2.2)*(sin({PI2}*{root}*ld(8))"
            f"+0.2*sin({PI2}*2*{root}*ld(8)))")

    # Very quiet brushed shaker on the off-beats from bar 3 for a little lo-fi motion.
    beat = BAR / 4
    shaker = (f"gte(t,{2 * BAR})*lt(t,{BAR * LAST_BAR})*0.3*{NOISE}"
              f"*exp(-mod(t+{beat / 2},{beat})*35)")

    # Reverb impulse: 2.4 s of decaying stereo noise (two seeds), lowpassed.
    ir = ["-f", "lavfi", "-i",
          f"aevalsrc='(2*random(0)-1)*exp(-t*2.6)|(2*random(1)-1)*exp(-t*2.6)':s={SR}:d=2.4"]

    g = ("[0]lowpass=f=1600,aformat=channel_layouts=stereo[pad];"
         "[1]lowpass=f=4200,aformat=channel_layouts=stereo,"
         "aecho=0.9:0.5:313|470:0.25|0.15[arp];"  # dotted-eighth-ish delay
         "[2]lowpass=f=400,aformat=channel_layouts=stereo[bass];"
         "[3]highpass=f=5000,lowpass=f=9000,aformat=channel_layouts=stereo[shk];"
         "[pad][arp][bass][shk]amix=inputs=4:weights=1 0.55 0.8 0.12:normalize=0,asplit[dry][tow];"
         "[4]lowpass=f=5000[irf];"
         "[tow][irf]afir=dry=10:wet=10,volume=0.18[wet];"
         "[dry][wet]amix=inputs=2:weights=1 1:normalize=0,"
         "vibrato=f=0.6:d=0.02,lowpass=f=8000,"
         f"afade=t=in:st=0:d=1.5,afade=t=out:st={DUR - 3.5}:d=3.5,"
         f"atrim=0:{DUR}[out]")
    render("music_bed_synth.wav",
           [src(pad, DUR), src(arp, DUR), src(bass, DUR), src(shaker, DUR), ir],
           g, -10, ch=2)  # ~-20 LUFS: a quiet bed under the SFX


if __name__ == "__main__":
    pen_scribble()
    tick()
    done_chime()
    pop()
    whoosh()
    hinge_click()
    count_ticks()
    music_bed()
