#!/usr/bin/env bash
# Visual check of the webcam in the editor: renders views offscreen into build/d-samples/.
# Needs build/LaochenStudio.app (scripts/build-app.sh), the synthetic camera projects in build/cam-demo/ and
# build/m3-samples/Sample.laochen (no camera). Works on copies; nothing is recorded, no permission is asked.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
B="$ROOT/build/LaochenStudio.app/Contents/MacOS/LaochenStudio"
O="$ROOT/build/d-samples"
mkdir -p "$O/projects"
for n in Demo Demo43 Cut; do rm -rf "$O/projects/$n.laochen"; cp -R "$ROOT/build/cam-demo/$n.laochen" "$O/projects/$n.laochen"; done
rm -rf "$O/projects/Sample.laochen"; cp -R "$ROOT/build/m3-samples/Sample.laochen" "$O/projects/Sample.laochen"
P="$O/projects"
"$B" --snapshot editor --project "$P/Demo.laochen"   --stage-aspect 3:4 --tab camera --select camera-window --time 1.5 --out "$O/editor-34-window.png"
"$B" --snapshot editor --project "$P/Demo43.laochen" --stage-aspect 4:3 --tab camera --select camera-window --time 1.5 --out "$O/editor-43-window.png"
"$B" --snapshot editor --project "$P/Demo.laochen"   --stage-aspect 3:4 --tab camera --select cam1 --time 5 --out "$O/editor-34-full.png"
"$B" --snapshot editor --project "$P/Demo43.laochen" --stage-aspect 4:3 --tab camera --select cam1 --time 5 --out "$O/editor-43-full.png"
"$B" --snapshot editor --project "$P/Cut.laochen"    --stage-aspect 3:4 --tab camera --select cam1 --time 4 --out "$O/timeline-cut-selected.png"
"$B" --snapshot editor --project "$P/Demo.laochen"   --stage-aspect 3:4 --tab camera --select cam2 --time 9.7 --out "$O/editor-34-hidden.png"
"$B" --snapshot editor --project "$P/Sample.laochen" --out "$O/editor-no-camera.png"
"$B" --snapshot record-camera --out "$O/hud-camera.png"
