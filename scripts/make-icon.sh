#!/usr/bin/env bash
# The app icon is Resources/AppIcon/AppIcon.icon (Icon Composer: background fill + SVG layers in Assets/, glass,
# shadow and translucency per group in icon.json). Open it in Xcode's Icon Composer to edit it by hand.
# This script, after an edit:
#   - refreshes Resources/AppIcon/AppIcon.icns, the fallback build-app.sh uses when actool is missing;
#   - renders previews (default, dark, clear) to build/icon-preview/ so the result can be looked at.
# Needs Xcode (actool, Icon Composer's ictool).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ICON="$ROOT/Resources/AppIcon/AppIcon.icon"
OUT="$ROOT/build/icon-preview"
ICTOOL="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

xcrun actool "$ICON" --compile "$TMP" --platform macosx --minimum-deployment-target 15.0 --app-icon AppIcon \
    --output-partial-info-plist "$TMP/partial.plist" >/dev/null
cp "$TMP/AppIcon.icns" "$ROOT/Resources/AppIcon/AppIcon.icns"
echo "Wrote $ROOT/Resources/AppIcon/AppIcon.icns"

mkdir -p "$OUT"
for rendition in Default Dark ClearLight ClearDark; do
    "$ICTOOL" "$ICON" --export-image --output-file "$OUT/$rendition.png" --platform macOS \
        --rendition "$rendition" --width 512 --height 512 --scale 2 >/dev/null
done
echo "Previews in $OUT"
