#!/bin/zsh
# Builds Clarity.app into ./build. Usage: Scripts/build-app.sh [debug|release] [build-path]
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
BUILD_PATH="${2:-.build}"
ARCH_ARGS=()
VERSION="$(< VERSION)"
if [[ ! "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]]; then
  echo "VERSION must contain a numeric major.minor.patch version" >&2
  exit 1
fi
source Scripts/signing.sh
if [[ "${MACDISPLAY_UNIVERSAL:-0}" == 1 ]]; then
  ARCH_ARGS=(--arch arm64 --arch x86_64)
fi
swift build -c "$CONFIG" --build-path "$BUILD_PATH" "${ARCH_ARGS[@]}"
BIN="$(swift build -c "$CONFIG" --build-path "$BUILD_PATH" "${ARCH_ARGS[@]}" --show-bin-path)/MacDisplay"
CLI="$(dirname "$BIN")/clarity-cli"
if [[ "$("$CLI" --version)" != "$VERSION" ]]; then
  echo "Standalone CLI version does not match VERSION" >&2
  exit 1
fi
APP="${MACDISPLAY_APP_PATH:-build/Clarity.app}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Clarity"
cp "$CLI" "$APP/Contents/MacOS/clarity-cli"
cp Resources/Clarity.sdef "$APP/Contents/Resources/"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Branding/AppIcon.icns Branding/MenuBarIcon.pdf "$APP/Contents/Resources/"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
if [[ -n "${MACDISPLAY_BUILD_VERSION:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $MACDISPLAY_BUILD_VERSION" "$APP/Contents/Info.plist"
fi
clarity_sign "$APP/Contents/MacOS/clarity-cli" app.clarity.display.cli
clarity_sign "$APP" app.clarity.display
echo "Built $APP"
