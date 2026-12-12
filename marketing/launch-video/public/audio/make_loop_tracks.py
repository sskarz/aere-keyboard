"""Build 36 s music candidates from GarageBand's Apple Loops (royalty-free for use in your own
compositions under the GarageBand licence). Run: python3 make_loop_tracks.py"""
import subprocess, os
L = "/Library/Audio/Apple Loops/Apple"
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "candidates")
D = 36.0
# stem: (file, gain, start_s, end_s)  -> the stem plays (looped) between start and end with short fades
TRACKS = {
  "A_full_moon_lofi_piano": [
    (f"{L}/01 Hip Hop/Full Moon Piano.caf", 1.0, 0.0, D),
    (f"{L}/01 Hip Hop/Full Moon Sub Bass.caf", 0.8, 2.8, 31.5),
    (f"{L}/01 Hip Hop/Full Moon Beat.caf", 0.6, 2.8, 31.5),
    (f"{L}/01 Hip Hop/Full Moon Synth Lead.caf", 0.45, 16.0, 26.0),
  ],
  "B_tokyo_dreams_chillwave": [
    (f"{L}/07 Chillwave/Tokyo Dreams Pad.caf", 0.8, 0.0, D),
    (f"{L}/07 Chillwave/Tokyo Dreams Guitar.caf", 0.9, 2.8, D),
    (f"{L}/07 Chillwave/Tokyo Dreams Bass.caf", 0.8, 5.5, 31.5),
    (f"{L}/07 Chillwave/Tokyo Dreams Delay Guitar.caf", 0.5, 16.0, 31.5),
  ],
  "C_moving_on_bells": [
    (f"{L}/01 Hip Hop/Moving On Bell Lead.caf", 1.0, 0.0, D),
    (f"{L}/01 Hip Hop/Moving On Droning Bass.caf", 0.7, 2.8, 31.5),
    (f"{L}/01 Hip Hop/Moving On Beat.caf", 0.55, 2.8, 31.5),
  ],
}
def stem_filter(i, g, s, e):
    fo = max(e - 1.2, s)
    return (f"[{i}:a]atrim=0:{D},asetpts=PTS-STARTPTS,aformat=sample_rates=48000:channel_layouts=stereo,"
            f"volume={g},afade=t=in:st={s}:d=0.6,afade=t=out:st={fo}:d=1.2[s{i}]")
for name, stems in TRACKS.items():
    args = ["ffmpeg", "-loglevel", "error", "-y"]
    for f, *_ in stems:
        args += ["-stream_loop", "-1", "-i", f]
    fl = [stem_filter(i, g, s, e) for i, (f, g, s, e) in enumerate(stems)]
    mix = "".join(f"[s{i}]" for i in range(len(stems)))
    fl.append(f"{mix}amix=inputs={len(stems)}:normalize=0,afade=t=in:st=0:d=0.4,afade=t=out:st={D-3}:d=3,"
              f"loudnorm=I=-18:TP=-2:LRA=11,aresample=48000[out]")
    args += ["-filter_complex", ";".join(fl), "-map", "[out]", "-t", str(D), "-c:a", "pcm_s16le",
             os.path.join(OUT, name + ".wav")]
    subprocess.run(args, check=True)
    print("made", name)
