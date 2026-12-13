#!/usr/bin/env python3
"""Vertanen & Kristensson "Noisy Typing" phone data -> the unit-grid tap recording both Aere's and Hex's replay tests read.

usage: vertanen_to_taps.py <noisy_typing dir> <out taps.json>
Uses vt_exp2/test/*_space.log: 24 people typing Enron-mobile sentences on a Nexus 4 portrait keyboard, with space taps.
Each tap's first touch sample (touch-down) becomes one tap. x, y go to the unit grid of tools/hex-head-to-head
(x 0..1 from q's left edge to p's right edge, y 0..1 over the three letter rows, y > 1 the space bar). A final space tap
is added, since the study's sentences end without one. Taps on backspace (x > 667 px, third row) drop the sentence. A tap between row 3 and the space bar goes to whichever is nearer.
Source layout: keyboard_nexus4.txt (centers, 63 x 87 px keys; q at x 38, p at x 731; rows at y 617, 733, 849; space at y 965).
"""
import glob, json, os, sys
root, out = sys.argv[1:3]
QL, PR = 38 - 31.5, 731 + 31.5            # q left edge, p right edge (px)
Y0, Y1 = 617 - 43.5, 849 + 43.5            # top of row 1, bottom of row 3
sentences, dropped = [], 0
for f in sorted(glob.glob(os.path.join(root, "phone/vt_exp2/test/*_space.log"))):
    ref = ident = None
    for line in open(f):
        if line.startswith("ID:"): ident = line.split(":", 1)[1].strip()
        elif line.startswith("REF:"): ref = line.split(":", 1)[1].strip()
        elif line.startswith("IN:") and ref is not None:
            taps, bad, t0 = [], False, None
            for tap in line[3:].strip().split("|"):
                x, y, t = (float(v) for v in tap.split(";")[0].split(","))
                if x > 667 and 806 < y < 892: bad = True
                ux = (x - QL) / (PR - QL)
                if y > 907:   # space bar row (the gap below row 3 splits at its midpoint): x maps onto 0.25..0.75 of the unit grid
                    ux = 0.25 + 0.5 * min(1, max(0, (x - 6.5) / (762.5 - 6.5))); uy = 1.25
                else:
                    uy = min(0.995, (y - Y0) / (Y1 - Y0))   # a tap in the gap under row 3 stays on row 3
                t0 = t if t0 is None else t0
                taps.append({"x": [round(ux, 5)], "y": [round(uy, 5)], "t": [t - t0]})
            if bad: dropped += 1
            else:
                taps.append({"x": [0.5], "y": [1.25], "t": [taps[-1]["t"][0] + 200]})
                sentences.append({"source": "vertanen-noisy-typing", "session": f"{os.path.basename(f)}:{ident}", "words": ref.split(), "taps": taps})
            ref = None
json.dump({"sentences": sentences}, open(out, "w"))
print(f"{len(sentences)} sentences, {sum(len(s['taps']) for s in sentences)} taps, {dropped} dropped (backspace)")
