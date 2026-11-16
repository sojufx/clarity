#!/bin/zsh
# Builds MacDisplay.app into ./build. Usage: Scripts/build-app.sh [debug|release] [build-path]
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
BUILD_PATH="${2:-.build}"
swift build -c "$CONFIG" --build-path "$BUILD_PATH"
BIN="$(swift build -c "$CONFIG" --build-path "$BUILD_PATH" --show-bin-path)/MacDisplay"
APP="build/MacDisplay.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MacDisplay"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --deep --sign - "$APP"
echo "Built $APP"
