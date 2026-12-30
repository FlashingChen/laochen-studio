#!/usr/bin/env bash
# Build, sign, package, notarize, and staple a macOS release.
#
#   VERSION=0.7.2 LAOCHEN_NOTARY_PROFILE=<profile> scripts/notarize-release.sh
#   OUT_DIR=/tmp/laochen-notarized-v072 VERSION=0.7.2 LAOCHEN_NOTARY_PROFILE=<profile> scripts/notarize-release.sh
#
# LAOCHEN_NOTARY_PROFILE is the name passed to `xcrun notarytool store-credentials`.
# LAOCHEN_SIGN_IDENTITY defaults to the first "Developer ID Application" certificate.
# Never put an Apple ID, app-specific password, API key, or private key in this file or the repo.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

VERSION="${VERSION:-0.7.2}"
OUT_DIR="${OUT_DIR:-$ROOT/build/notarized}"
PROFILE="${LAOCHEN_NOTARY_PROFILE:-}"
ARCH="$(uname -m)"
STEM="LaochenStudio-v${VERSION}-macos-${ARCH}"

if [[ -z "$PROFILE" ]]; then
    echo "error: set LAOCHEN_NOTARY_PROFILE to a notarytool keychain profile name" >&2
    echo "create one once with: xcrun notarytool store-credentials <profile-name>" >&2
    exit 1
fi

if [[ -z "${LAOCHEN_SIGN_IDENTITY:-}" ]]; then
    LAOCHEN_SIGN_IDENTITY="$(security find-identity -v -p codesigning \
        | sed -n 's/.*"\(Developer ID Application:[^"]*\)".*/\1/p' \
        | head -1)"
fi
if [[ -z "${LAOCHEN_SIGN_IDENTITY:-}" || "$LAOCHEN_SIGN_IDENTITY" == "-" ]]; then
    echo "error: no Developer ID Application identity; set LAOCHEN_SIGN_IDENTITY" >&2
    exit 1
fi

echo "==> version $VERSION"
echo "==> sign identity: $LAOCHEN_SIGN_IDENTITY"
echo "==> notary keychain profile: $PROFILE"
echo "==> output: $OUT_DIR"

export LAOCHEN_SIGN_IDENTITY
export LAOCHEN_HARDENED_RUNTIME=1
export CONFIG=release
export VERSION
scripts/build-app.sh

APP="$ROOT/build/LaochenStudio.app"
CLI="$ROOT/build/laochen"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/laochen-notarize.XXXXXX")"
TMP_ZIP="$WORK/submit.zip"
STAGE=""
DMG_STAGE=""
cleanup() {
    rm -rf "$WORK"
    if [[ -n "${STAGE:-}" ]]; then rm -rf "$STAGE"; fi
    if [[ -n "${DMG_STAGE:-}" ]]; then rm -rf "$DMG_STAGE"; fi
    return 0
}
trap cleanup EXIT

stage_payload() {
    local dest="$1"
    mkdir -p "$dest"
    cp -R "$APP" "$dest/LaochenStudio.app"
    cp "$CLI" "$dest/laochen"
    chmod +x "$dest/laochen"
}

echo "==> notarize app and CLI"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/laochen-notary-stage.XXXXXX")"
stage_payload "$STAGE"
rm -f "$TMP_ZIP"
ditto -c -k --sequesterRsrc "$STAGE" "$TMP_ZIP"
xcrun notarytool submit "$TMP_ZIP" --keychain-profile "$PROFILE" --wait
rm -rf "$STAGE"
STAGE=""

echo "==> staple app"
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
if xcrun stapler staple "$CLI"; then
    xcrun stapler validate "$CLI" || true
else
    echo "==> stapler left the CLI ticket online; the binary stays Developer ID signed" >&2
fi

echo "==> disk image"
mkdir -p "$OUT_DIR"
DMG="$OUT_DIR/${STEM}.dmg"
rm -f "$DMG"
DMG_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/laochen-dmg-stage.XXXXXX")"
stage_payload "$DMG_STAGE"
ln -s /Applications "$DMG_STAGE/Applications"
hdiutil create \
    -volname "Laochen Studio ${VERSION}" \
    -srcfolder "$DMG_STAGE" \
    -ov \
    -format UDZO \
    "$DMG"
rm -rf "$DMG_STAGE"
DMG_STAGE=""
codesign --force --timestamp --sign "$LAOCHEN_SIGN_IDENTITY" "$DMG"

echo "==> notarize and staple disk image"
xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"

echo "==> zip stapled app and signed CLI"
ZIP="$OUT_DIR/${STEM}.zip"
rm -f "$ZIP"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/laochen-zip-stage.XXXXXX")"
stage_payload "$STAGE"
ditto -c -k --sequesterRsrc "$STAGE" "$ZIP"
rm -rf "$STAGE"
STAGE=""

(
    cd "$OUT_DIR"
    shasum -a 256 "${STEM}.zip" "${STEM}.dmg" > SHA256SUMS.txt
)

echo "==> verify"
codesign --verify --deep --strict --verbose=2 "$APP"
codesign --verify --deep --strict --verbose=2 "$CLI"
spctl --assess --type execute -vvv "$APP"
spctl --assess --type open --context context:primary-signature -vvv "$DMG"
xcrun stapler validate "$APP"
xcrun stapler validate "$DMG"

echo
echo "Done:"
echo "  $DMG"
echo "  $ZIP"
echo "  $OUT_DIR/SHA256SUMS.txt"
ls -l "$OUT_DIR/${STEM}.dmg" "$OUT_DIR/${STEM}.zip" "$OUT_DIR/SHA256SUMS.txt"
