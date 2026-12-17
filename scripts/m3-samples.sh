#!/usr/bin/env bash
# Render and export check with synthetic data only: builds a project from an ffmpeg test pattern plus a synthetic
# cursor.jsonl and sine wavs, applies edits, renders PNG frames and exports 16:9 and 9:16 MP4s.
# Output: build/m3-samples/. Needs: build/laochen (scripts/build-app.sh), ffmpeg, ffprobe, jq, python3.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/build/m3-samples"
L="$ROOT/build/laochen"
WORK="$OUT/work"
rm -rf "$OUT"; mkdir -p "$WORK"

ffmpeg -v error -y -f lavfi -i "testsrc2=size=1920x1080:rate=60" -f lavfi -i "sine=frequency=440:sample_rate=48000" \
    -t 12 -c:v libx264 -preset veryfast -crf 18 -pix_fmt yuv420p -c:a aac "$WORK/test.mp4"
ffmpeg -v error -y -i "$WORK/test.mp4" -an -c:v copy "$WORK/screen.mov"
ffmpeg -v error -y -f lavfi -i "sine=frequency=330:sample_rate=48000:duration=12" -ac 1 -c:a pcm_f32le "$WORK/mic.wav"
ffmpeg -v error -y -f lavfi -i "sine=frequency=660:sample_rate=48000:duration=12" -ac 2 -c:a pcm_f32le "$WORK/system.wav"
python3 "$ROOT/scripts/gen-synthetic-cursor.py" "$WORK/cursor.jsonl" 12

# The CLI cannot attach cursor/audio tracks to an imported video (recording does it), so for this fixture we
# put the files in the package and add the sources to project.json while the host does not have it open.
"$L" project new Sample --from-video "$WORK/screen.mov" --dir "$OUT" --json >/dev/null
PKG="$OUT/Sample.laochen"
"$L" project close --project "$PKG" --json >/dev/null || true
cp "$WORK/cursor.jsonl" "$WORK/mic.wav" "$WORK/system.wav" "$PKG/"
jq '.sources.mic={file:"mic.wav"} | .sources.system={file:"system.wav"} | .sources.cursor={file:"cursor.jsonl"}' "$PKG/project.json" > "$PKG/project.json.tmp"
mv "$PKG/project.json.tmp" "$PKG/project.json"
"$L" project open "$PKG" --json >/dev/null

cat > "$WORK/edits.json" <<'JSON'
{"label": "m3 sample edits", "ops": [
 {"op": "zoom.add", "start": 3.0, "end": 5.6, "at": [0.6, 0.45], "scale": 2.2, "source": true},
 {"op": "zoom.add", "start": 8.0, "end": 10.6, "at": [0.3, 0.6], "scale": 2.0, "source": true},
 {"op": "tilt.add", "time": 5.6, "rotateX": 0, "rotateY": 0, "source": true},
 {"op": "tilt.add", "time": 7.0, "rotateX": 12, "rotateY": -16, "perspective": 0.6, "source": true},
 {"op": "tilt.add", "time": 9.5, "rotateX": 12, "rotateY": -16, "perspective": 0.6, "source": true},
 {"op": "tilt.add", "time": 11.0, "rotateX": 0, "rotateY": 0, "source": true},
 {"op": "edit.speed", "start": 10.4, "end": 11.6, "factor": 4, "source": true},
 {"op": "edit.delete-range", "start": 1.0, "end": 2.0, "source": true}
]}
JSON
"$L" apply "$WORK/edits.json" --project "$PKG" --json >/dev/null
"$L" edit list --project "$PKG"
