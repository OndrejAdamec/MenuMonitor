#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="MenuMonitor"
APP_BUNDLE="$ROOT/$APP_NAME.app"

swift build --package-path "$ROOT" --configuration release
BIN_DIR="$(swift build --package-path "$ROOT" --configuration release --show-bin-path)"
EXECUTABLE="$BIN_DIR/$APP_NAME"
plutil -lint "$ROOT/MenuMonitor-Info.plist"

# Keep the existing app if compilation or signing fails.
STAGING="$(mktemp -d "$ROOT/.MenuMonitor-build.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
STAGED_APP="$STAGING/$APP_NAME.app"
mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources"
cp "$ROOT/MenuMonitor-Info.plist" "$STAGED_APP/Contents/Info.plist"
cp "$EXECUTABLE" "$STAGED_APP/Contents/MacOS/$APP_NAME"
chmod +x "$STAGED_APP/Contents/MacOS/$APP_NAME"

codesign --force --sign - "$STAGED_APP"
codesign --verify --strict "$STAGED_APP"
rm -rf "$APP_BUNDLE"
mv "$STAGED_APP" "$APP_BUNDLE"
echo "Built $APP_BUNDLE"
