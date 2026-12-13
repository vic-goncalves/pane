#!/bin/sh
# Builds "Pane.app" into ./build. Usage: scripts/build-app.sh [debug|release]
set -eu

CONFIG="${1:-release}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Pane.app"

cd "$ROOT"
swift build -c "$CONFIG"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/ScreenshotStudio"

rm -rf "$APP" "$ROOT/build/Screenshot Studio.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/ScreenshotStudio"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"

ICONSET="$ROOT/build/AppIcon.iconset"
if [ ! -f "$ROOT/build/AppIcon.icns" ] || [ "$ROOT/scripts/make-icon.swift" -nt "$ROOT/build/AppIcon.icns" ]; then
    rm -rf "$ICONSET"
    swift "$ROOT/scripts/make-icon.swift" "$ICONSET"
    iconutil -c icns "$ICONSET" -o "$ROOT/build/AppIcon.icns"
    rm -rf "$ICONSET"
fi
cp "$ROOT/build/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

# macOS ties Screen Recording permission to the code signature. An ad-hoc signature changes with every
# build, which silently invalidates the grant, so sign with a real identity when one is available.
# Override with SIGN_IDENTITY="<name or hash>"; SIGN_IDENTITY=- forces ad-hoc.
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
if [ -z "$IDENTITY" ] || [ "$IDENTITY" = "-" ]; then
    echo "warning: signing ad-hoc; Screen Recording permission must be re-granted after each rebuild" >&2
    IDENTITY="-"
fi
codesign --force --deep --sign "$IDENTITY" "$APP"
echo "Built $APP"
