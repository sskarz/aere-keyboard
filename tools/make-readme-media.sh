#!/bin/bash
# Turns the simulator recordings in marketing/launch-video/public/footage/ into the short GIFs shown in
# the README (docs/media/*.gif). Needs ffmpeg (brew install ffmpeg). Run from the repo root.
set -euo pipefail
command -v ffmpeg >/dev/null || { echo "ffmpeg is needed (brew install ffmpeg)" >&2; exit 1; }
SRC=marketing/launch-video/public/footage
OUT=docs/media
mkdir -p "$OUT"

# gif <name> <source clip> <start s> <end s> <speed> <crop w:h:x:y> <output width> [fps]
gif() {
    local name=$1 clip=$2 start=$3 end=$4 speed=$5 crop=$6 width=$7 fps=${8:-14}
    ffmpeg -v error -y -ss "$start" -to "$end" -i "$SRC/$clip" -filter_complex \
        "setpts=PTS/$speed,fps=$fps,crop=$crop,scale=$width:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=96:stats_mode=diff[p];[b][p]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle" \
        "$OUT/$name.gif"
    printf '%-20s %s\n' "$name.gif" "$(du -h "$OUT/$name.gif" | cut -f1)"
}

# iPhone 17 Pro clips are 1206x2622: keep the message field and the keyboard.
PHONE=1206:1500:0:1122
gif dictate      17pro-dictate.mp4 2.0 14.0 1.0 $PHONE 480
gif punctuation  17pro-emoji.mp4   1.0 15.0 1.0 $PHONE 480
gif typing       17pro-typing.mp4  0.5 15.5 2.0 $PHONE 480
gif bottom-row   17pro-editor.mp4  0.0 18.0 1.0 1206:2622:0:0 330
# iPhone Duo, unfolded (2852x2006, landscape) and closed (1398x2034).
gif duo-unfolded duo-open.mp4      2.0 19.0 1.0 2852:1010:0:996 760
gif duo-closed   duo-closed.mp4    2.0 17.0 1.0 1398:900:0:1134 480
