#!/bin/zsh
# Builds Clarity.app into ./build. Usage: Scripts/build-app.sh [debug|release] [build-path]
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
BUILD_PATH="${2:-.build}"
ARCH_ARGS=()
source Scripts/signing.sh
if [[ "${MACDISPLAY_UNIVERSAL:-0}" == 1 ]]; then
  ARCH_ARGS=(--arch arm64 --arch x86_64)
fi
swift build -c "$CONFIG" --build-path "$BUILD_PATH" "${ARCH_ARGS[@]}"
BIN="$(swift build -c "$CONFIG" --build-path "$BUILD_PATH" "${ARCH_ARGS[@]}" --show-bin-path)/MacDisplay"
APP="${MACDISPLAY_APP_PATH:-build/Clarity.app}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Clarity"
cp "$(dirname "$BIN")/clarity-cli" "$APP/Contents/MacOS/clarity-cli"
cp Resources/Clarity.sdef "$APP/Contents/Resources/"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Branding/AppIcon.icns Branding/MenuBarIcon.pdf "$APP/Contents/Resources/"
if [[ -n "${MACDISPLAY_VERSION:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $MACDISPLAY_VERSION" "$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${MACDISPLAY_BUILD_VERSION:?}" "$APP/Contents/Info.plist"
fi
clarity_sign "$APP/Contents/MacOS/clarity-cli" app.clarity.display.cli
clarity_sign "$APP" app.clarity.display
echo "Built $APP"
