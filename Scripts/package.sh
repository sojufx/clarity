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
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/clarity-package.XXXXXX")"
MOUNT_POINT="$WORK_DIR/volume"
MOUNTED=0
cleanup() {
  if [[ "$MOUNTED" == 1 ]]; then
    hdiutil detach "$MOUNT_POINT" -force >/dev/null 2>&1 || true
  fi
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT
APP="$WORK_DIR/Clarity.app"
mkdir -p dist
MACDISPLAY_APP_PATH="$APP" MACDISPLAY_VERSION="$VERSION" \
  MACDISPLAY_BUILD_VERSION="$BUILD_VERSION" MACDISPLAY_UNIVERSAL="$UNIVERSAL" \
  Scripts/build-app.sh release "${MACDISPLAY_PACKAGE_BUILD_PATH:-.build-pkg}"

[[ -x "$APP/Contents/MacOS/clarity-cli" ]] || { echo "Bundled CLI missing" >&2; exit 1; }

ZIP="dist/Clarity-$VERSION.zip"
DMG="dist/Clarity-$VERSION.dmg"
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
ditto "$APP" "$WORK_DIR/dmg/Clarity.app"
ln -s /Applications "$WORK_DIR/dmg/Applications"
mkdir "$WORK_DIR/dmg/.background" "$MOUNT_POINT"
cp Branding/dmg-background.tiff "$WORK_DIR/dmg/.background/dmg-background.tiff"
hdiutil create -volname Clarity -fs HFS+ -srcfolder "$WORK_DIR/dmg" -format UDRW "$WORK_DIR/readwrite.dmg"
hdiutil attach "$WORK_DIR/readwrite.dmg" -nobrowse -mountpoint "$MOUNT_POINT"
MOUNTED=1
if ! /usr/bin/perl -e '
  my $pid = fork();
  die "fork: $!" unless defined $pid;
  if (!$pid) { exec @ARGV; die "exec: $!"; }
  $SIG{ALRM} = sub { kill "TERM", $pid; waitpid($pid, 0); exit 124; };
  alarm 20;
  waitpid($pid, 0);
  alarm 0;
  exit($? == -1 ? 1 : $? >> 8);
' /usr/bin/osascript - "$MOUNT_POINT" <<'APPLESCRIPT'
on run argv
    set volumeFolder to POSIX file (item 1 of argv) as alias
    tell application "Finder"
        open volumeFolder
        set volumeWindow to container window of volumeFolder
        set current view of volumeWindow to icon view
        set toolbar visible of volumeWindow to false
        set sidebar width of volumeWindow to 0
        set statusbar visible of volumeWindow to false
        set pathbar visible of volumeWindow to false
        set bounds of volumeWindow to {100, 100, 760, 500}
        set viewOptions to icon view options of volumeWindow
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 128
        set text size of viewOptions to 12
        set background picture of viewOptions to file ".background:dmg-background.tiff" of volumeFolder
        set position of item "Clarity.app" of volumeFolder to {170, 200}
        set position of item "Applications" of volumeFolder to {490, 200}
        update volumeFolder without registering applications
        delay 2
        close volumeWindow
    end tell
end run
APPLESCRIPT
then
  echo "Warning: Finder layout unavailable; creating a plain working DMG." >&2
fi
cp Branding/AppIcon.icns "$MOUNT_POINT/.VolumeIcon.icns"
if command -v SetFile >/dev/null 2>&1; then
  SetFile -a C "$MOUNT_POINT" || echo "Warning: could not set volume icon." >&2
fi
sync
hdiutil detach "$MOUNT_POINT"
MOUNTED=0
hdiutil convert "$WORK_DIR/readwrite.dmg" -format UDZO -o "$DMG"
if [[ -n "${DEVELOPER_ID:-}" && -n "${NOTARY_PROFILE:-}" ]]; then
  codesign --force --timestamp --sign "$DEVELOPER_ID" "$DMG"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
fi
echo "Created $ZIP and $DMG"
