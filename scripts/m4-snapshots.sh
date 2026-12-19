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
# The zoom lane: the hover dot, and a zoom being drawn by a drag that started on the playhead (snap guide).
"$B" --snapshot editor --tab zoom --project "$P" --timeline-dot 6.4 --timeline-hover z2 --out "$O/timeline-dot.png"
"$B" --snapshot editor --tab zoom --project "$P" --timeline-draft 5.2,6.9 --timeline-guide 5.2 --out "$O/timeline-draft.png"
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

# The project library on a throwaway folder: three copies of the sample (one recently changed) and a crashed recording.
LIB="$(mktemp -d -t laochen-lib)"
cp -c -R "$P" "$LIB/Onboarding walkthrough.laochen" 2>/dev/null || cp -R "$P" "$LIB/Onboarding walkthrough.laochen"
cp -c -R "$P" "$LIB/Settings demo.laochen" 2>/dev/null || cp -R "$P" "$LIB/Settings demo.laochen"
cp -c -R "$P" "$LIB/Release notes v2.laochen" 2>/dev/null || cp -R "$P" "$LIB/Release notes v2.laochen"
for n in "Onboarding walkthrough" "Settings demo" "Release notes v2"; do
    /usr/bin/sed -i '' "s/\"name\" : \"[^\"]*\"/\"name\" : \"$n\"/" "$LIB/$n.laochen/project.json"
done
touch -t 202601051200 "$LIB/Release notes v2.laochen/project.json"
mkdir -p "$LIB/Recording 2026-12-01 10.00.00.laochen" && echo '{}' > "$LIB/Recording 2026-12-01 10.00.00.laochen/recording.json"
touch -t 202612011000 "$LIB/Recording 2026-12-01 10.00.00.laochen"
"$B" --snapshot library --folder "$LIB" --select "Settings demo" --out "$O/library.png"
"$B" --snapshot library --folder "$LIB" --size 1100x720 --query "demo" --out "$O/library-search.png"
rm -rf "$LIB"
