#!/bin/bash
# render.sh CAST OUTDIR  : cast -> frames -> demo.mp4 + demo.gif, then the leak checks.
# Needs python3, ffmpeg. Makes its own venv with pyte and pillow.
set -eu
CAST="$1"; OUT="$2"; HERE="$(cd "$(dirname "$0")" && pwd -P)"
mkdir -p "$OUT"
python3 -m venv "$OUT/venv"
"$OUT/venv/bin/pip" -q install pyte pillow
"$HERE/leakcheck.sh" "$CAST"
python3 -I "$HERE/leakcheck.py" --generic "$CAST"
"$OUT/venv/bin/python" "$HERE/render.py" "$CAST" "$OUT" 10
"$HERE/leakcheck.sh" "$OUT/screens.txt"
python3 -I "$HERE/leakcheck.py" --generic "$OUT/screens.txt"
cd "$OUT"
ffmpeg -loglevel error -y -f concat -safe 0 -i frames.txt -vf "format=yuv420p" -r 10 -movflags +faststart demo.mp4
W=960
ffmpeg -loglevel error -y -f concat -safe 0 -i frames.txt -vf "fps=8,scale=$W:-1:flags=lanczos,split[a][b];[a]palettegen=max_colors=96[p];[b][p]paletteuse=dither=none" demo.gif
ls -l demo.mp4 demo.gif
"$HERE/leakcheck.sh" demo.mp4 demo.gif
