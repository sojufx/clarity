#!/bin/zsh
set -euo pipefail
cd "$(dirname "$0")/.."

UNIVERSAL=0
if [[ $# -gt 0 ]]; then
  if [[ $# -ne 1 || "$1" != --universal ]]; then
    echo "Usage: Scripts/package.sh [--universal]" >&2
    exit 2
  fi
  UNIVERSAL=1
fi

VERSION="$(< VERSION)"
if [[ ! "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]; then
  echo "VERSION must contain a numeric major.minor.patch version" >&2
  exit 1
fi
BUILD_VERSION="$(git rev-list --count HEAD 2>/dev/null || date +%Y%m%d%H%M)"
[[ "$BUILD_VERSION" != 0 ]] || BUILD_VERSION=1
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/macdisplay-package.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT
APP="$WORK_DIR/MacDisplay.app"
mkdir -p dist
MACDISPLAY_APP_PATH="$APP" MACDISPLAY_VERSION="$VERSION" \
  MACDISPLAY_BUILD_VERSION="$BUILD_VERSION" MACDISPLAY_UNIVERSAL="$UNIVERSAL" \
  Scripts/build-app.sh release .build-pkg

ZIP="dist/MacDisplay-$VERSION.zip"
DMG="dist/MacDisplay-$VERSION.dmg"
if [[ -n "${DEVELOPER_ID:-}" && -n "${NOTARY_PROFILE:-}" ]]; then
  ditto -c -k --keepParent "$APP" "$WORK_DIR/notarize.zip"
  xcrun notarytool submit "$WORK_DIR/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
else
  echo "Notarization skipped (set both DEVELOPER_ID and NOTARY_PROFILE to enable)."
fi

rm -f "$ZIP" "$DMG"
ditto -c -k --keepParent "$APP" "$ZIP"
mkdir "$WORK_DIR/dmg"
ditto "$APP" "$WORK_DIR/dmg/MacDisplay.app"
ln -s /Applications "$WORK_DIR/dmg/Applications"
hdiutil create -volname MacDisplay -srcfolder "$WORK_DIR/dmg" -format UDZO "$DMG"
if [[ -n "${DEVELOPER_ID:-}" && -n "${NOTARY_PROFILE:-}" ]]; then
  codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
fi
echo "Created $ZIP and $DMG"
