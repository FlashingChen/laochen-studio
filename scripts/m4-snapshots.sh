#!/usr/bin/env bash
# GUI visual check: renders the app's views offscreen (no window, no screen capture) into build/m4-samples/.
# Needs build/LaochenStudio.app (scripts/build-app.sh) and build/m3-samples/Sample.laochen (scripts/m3-samples.sh).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
B="$ROOT/build/LaochenStudio.app/Contents/MacOS/LaochenStudio"
P="${1:-$ROOT/build/m3-samples/Sample.laochen}"
O="$ROOT/build/m4-samples"
mkdir -p "$O"
for t in zoom tilt cursor style audio; do "$B" --snapshot editor --tab $t --project "$P" --out "$O/editor-$t.png"; done
"$B" --snapshot agent --project "$P" --out "$O/agent.png"
"$B" --snapshot history --project "$P" --out "$O/history.png"
"$B" --snapshot export --project "$P" --out "$O/export-idle.png"
"$B" --snapshot export --phase busy --aspect 9:16 --project "$P" --out "$O/export-busy-916.png"
"$B" --snapshot export --phase done --aspect 1:1 --project "$P" --out "$O/export-done-11.png"
"$B" --snapshot record-idle --out "$O/record-idle.png"
"$B" --snapshot record-countdown --out "$O/record-countdown.png"
"$B" --snapshot record-recording --out "$O/record-recording.png"
"$B" --snapshot record-camera --out "$O/record-camera.png"          # HUD, camera toggle on, two cameras
"$B" --snapshot camera-preview --size 400x300 --out "$O/camera-preview.png"   # the floating live preview, placeholder picture
