#!/usr/bin/env bash
# Export speed check: a synthetic 30 s 1080p60 clip with cursor, zoom and tilt, exported to 1080p60 HEVC and H.264.
# Needs a release build: CONFIG=release scripts/build-app.sh
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/build/m3-perf"; L="$ROOT/build/laochen"
rm -rf "$OUT"; mkdir -p "$OUT"
ffmpeg -v error -y -f lavfi -i "testsrc2=size=1920x1080:rate=60" -t 30 -c:v libx264 -preset veryfast -crf 20 -pix_fmt yuv420p "$OUT/screen.mov"
ffmpeg -v error -y -f lavfi -i "sine=frequency=330:sample_rate=48000:duration=30" -ac 1 -c:a pcm_f32le "$OUT/mic.wav"
python3 "$ROOT/scripts/gen-synthetic-cursor.py" "$OUT/cursor.jsonl" 30
"$L" project new Perf --from-video "$OUT/screen.mov" --dir "$OUT" --json >/dev/null
PKG="$OUT/Perf.laochen"
"$L" project close --project "$PKG" --json >/dev/null
cp "$OUT/cursor.jsonl" "$OUT/mic.wav" "$PKG/"
jq '.sources.mic={file:"mic.wav"} | .sources.cursor={file:"cursor.jsonl"}' "$PKG/project.json" > "$PKG/p.tmp" && mv "$PKG/p.tmp" "$PKG/project.json"
"$L" project open "$PKG" --json >/dev/null
echo '{"ops":[{"op":"zoom.add","start":3,"end":8,"at":[0.6,0.45],"scale":2.2,"source":true},{"op":"zoom.add","start":15,"end":22,"at":[0.3,0.6],"scale":2,"source":true},{"op":"tilt.add","time":10,"rotateX":10,"rotateY":-14,"source":true},{"op":"tilt.add","time":25,"rotateX":0,"rotateY":0,"source":true}]}' > "$OUT/e.json"
"$L" apply "$OUT/e.json" --project "$PKG" --json >/dev/null
for codec in hevc h264; do
  echo "== $codec 1080p60, 30 s"
  "$L" export --out "$OUT/$codec.mp4" --codec $codec --fps 60 --resolution 1080p --project "$PKG" 2>/dev/null | grep -E "seconds|speedFactor|framesPerSecond|frames:"
done
