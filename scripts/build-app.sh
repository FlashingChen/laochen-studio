#!/usr/bin/env bash
# Builds the package and assembles build/LaochenStudio.app with the laochen CLI next to it.
#   scripts/build-app.sh            debug build (default)
#   CONFIG=release scripts/build-app.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

CONFIG="${CONFIG:-debug}"
BUILD_DIR="$ROOT/build"
APP="$BUILD_DIR/LaochenStudio.app"
VERSION="${VERSION:-0.4.0}"

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/LaochenStudio" "$APP/Contents/MacOS/LaochenStudio"
# App icon: the layered Icon Composer file, compiled by actool into Assets.car (Liquid Glass on macOS 26+) plus
# AppIcon.icns for macOS 15. Without Xcode's actool, the committed AppIcon.icns (scripts/make-icon.sh) is used.
if ! xcrun actool "$ROOT/Resources/AppIcon/AppIcon.icon" --compile "$APP/Contents/Resources" --platform macosx \
        --minimum-deployment-target 15.0 --app-icon AppIcon \
        --output-partial-info-plist "$BUILD_DIR/AppIcon-partial.plist" >/dev/null 2>&1; then
    echo "==> actool unavailable, using Resources/AppIcon/AppIcon.icns"
    cp "$ROOT/Resources/AppIcon/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

# Bundled wallpapers: copy Resources/Wallpapers into the app bundle when it contains image files.
if [[ -d "$ROOT/Resources/Wallpapers" ]]; then
    if find "$ROOT/Resources/Wallpapers" -maxdepth 1 -type f \
        \( -iname '*.heic' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.tif' -o -iname '*.tiff' \) \
        | grep -q .; then
        echo "==> copying bundled wallpapers"
        mkdir -p "$APP/Contents/Resources/Wallpapers"
        find "$ROOT/Resources/Wallpapers" -maxdepth 1 -type f \
            \( -iname '*.heic' -o -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.tif' -o -iname '*.tiff' \) \
            -exec cp {} "$APP/Contents/Resources/Wallpapers/" \;
    fi
fi

# Bundled agent skill: copy Resources/Skill into the app bundle.
if [[ -d "$ROOT/Resources/Skill" ]]; then
    echo "==> copying bundled agent skill"
    rm -rf "$APP/Contents/Resources/Skill"
    cp -R "$ROOT/Resources/Skill" "$APP/Contents/Resources/Skill"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>studio.laochen.app</string>
    <key>CFBundleName</key><string>LaochenStudio</string>
    <key>CFBundleDisplayName</key><string>Laochen Studio</string>
    <key>CFBundleExecutable</key><string>LaochenStudio</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Laochen Studio records your screen to create demo videos.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>Laochen Studio records your microphone as a separate audio track.</string>
    <key>NSCameraUsageDescription</key>
    <string>Laochen Studio records your camera when you select Camera Only or enable the camera track.</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Laochen Studio Project</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Owner</string>
            <key>LSTypeIsPackage</key><true/>
            <key>LSItemContentTypes</key>
            <array><string>studio.laochen.project</string></array>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>studio.laochen.project</string>
            <key>UTTypeDescription</key><string>Laochen Studio Project</string>
            <key>UTTypeConformsTo</key>
            <array><string>com.apple.package</string><string>public.composite-content</string></array>
            <key>UTTypeTagSpecification</key>
            <dict><key>public.filename-extension</key><array><string>laochen</string></array></dict>
        </dict>
    </array>
</dict>
</plist>
PLIST

echo "==> copying CLI"
cp "$BIN_DIR/laochen" "$BUILD_DIR/laochen"
cp "$BIN_DIR/laochen" "$APP/Contents/MacOS/laochen"

# No LSUIElement: the app is a normal app when a person opens it. The CLI starts it with `open -g -a ... --args --background`,
# which keeps it windowless (accessory activation policy, no Dock icon) until the user opens it.

# Signing. Default builds do not enable the hardened runtime, so camera, microphone, and screen
# capture rely on the Info.plist usage strings plus the TCC grant. Notarized builds set
# LAOCHEN_HARDENED_RUNTIME=1, which signs with --options runtime --timestamp and
# scripts/LaochenStudio.entitlements (camera + microphone). ScreenCaptureKit, Accessibility,
# Input Monitoring, and Metal need no extra entitlement.
# macOS ties screen-recording, microphone, and input permissions to the app's code signature.
# An ad-hoc signature changes with every build, so macOS asks again after each rebuild. A real certificate
# keeps the same designated requirement (bundle id + team), so the permission survives rebuilds.
#   LAOCHEN_SIGN_IDENTITY="Apple Development: ..."   use this identity (name or SHA-1)
#   LAOCHEN_SIGN_IDENTITY=-                          force ad-hoc
# Default: the first working "Apple Development" identity in the keychain, else "Developer ID Application", else ad-hoc.
# A listed identity can still be unusable (a revoked certificate gets the binary killed at launch), so each
# candidate signs a throwaway copy of /bin/echo that must pass a revocation check and run.
identity_works() {
    local probe
    probe="$(mktemp -t laochen-sign)"
    cp /bin/echo "$probe" && chmod 755 "$probe"
    if codesign --force --sign "$1" "$probe" >/dev/null 2>&1 \
        && ! spctl --assess --type execute -vv "$probe" 2>&1 | grep -qiE "REVOKED|EXPIRED" \
        && "$probe" ok >/dev/null 2>&1; then
        rm -f "$probe"; return 0
    fi
    rm -f "$probe"; return 1
}
pick_identity() {
    if [[ -n "${LAOCHEN_SIGN_IDENTITY:-}" ]]; then echo "$LAOCHEN_SIGN_IDENTITY"; return; fi
    local list sha
    list="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    for kind in "Apple Development" "Developer ID Application"; do
        while read -r sha; do
            [[ -z "$sha" ]] && continue
            if identity_works "$sha"; then echo "$sha"; return; fi
            echo "==> skipping unusable signing identity $sha" >&2
        done < <(echo "$list" | grep "\"$kind" | awk '{print $2}')
    done
    echo "-"
}
IDENTITY="$(pick_identity)"
if [[ "$IDENTITY" == "-" ]]; then
    echo "==> ad-hoc codesign (macOS will ask for screen recording again after every rebuild)"
else
    echo "==> codesign with $IDENTITY"
fi
if [[ "${LAOCHEN_HARDENED_RUNTIME:-}" == "1" ]]; then
    if [[ "$IDENTITY" == "-" ]]; then
        echo "error: LAOCHEN_HARDENED_RUNTIME=1 needs LAOCHEN_SIGN_IDENTITY set to a Developer ID Application certificate" >&2
        exit 1
    fi
    ENTITLEMENTS="$ROOT/scripts/LaochenStudio.entitlements"
    echo "==> hardened runtime + secure timestamp"
    echo "==> entitlements $ENTITLEMENTS"
    # Inside-out: sign the nested CLI, then the bundle. --deep is for verification only.
    codesign --force --options runtime --timestamp --sign "$IDENTITY" \
        --identifier studio.laochen.cli "$APP/Contents/MacOS/laochen"
    codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" \
        --identifier studio.laochen.app "$APP"
    codesign --force --options runtime --timestamp --sign "$IDENTITY" \
        --identifier studio.laochen.cli "$BUILD_DIR/laochen"
    codesign --verify --deep --strict --verbose=2 "$APP"
    codesign --verify --deep --strict --verbose=2 "$BUILD_DIR/laochen"
else
    codesign --force --sign "$IDENTITY" --identifier studio.laochen.cli "$APP/Contents/MacOS/laochen"
    codesign --force --sign "$IDENTITY" --identifier studio.laochen.app "$APP"
    codesign --force --sign "$IDENTITY" --identifier studio.laochen.cli "$BUILD_DIR/laochen"
    codesign --verify --verbose=1 "$APP"
fi
codesign -dr - "$APP" 2>&1 | grep designated || true

echo
echo "Done:"
echo "  $APP"
echo "  $BUILD_DIR/laochen   (finds LaochenStudio.app next to itself)"
