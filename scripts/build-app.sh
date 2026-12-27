#!/usr/bin/env bash
# Build ChapelTap.app from the Swift package. No Xcode project required;
# the Command Line Tools are enough.
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIGURATION="${1:-release}"
APP_DIR="build/ChapelTap.app"

echo "Building ChapelTap ($CONFIGURATION)…"
swift build -c "$CONFIGURATION"

BIN_PATH="$(swift build -c "$CONFIGURATION" --show-bin-path)/ChapelTap"

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/ChapelTap"
cp app/Info.plist "$APP_DIR/Contents/Info.plist"

# Ad-hoc signature: enough to run locally and to keep macOS privacy
# prompts (Local Network) attached to a stable identity.
codesign --force --deep --sign - "$APP_DIR"

echo "Built $APP_DIR"
echo "Run it with: open $APP_DIR"
echo "Install it with: cp -R $APP_DIR /Applications/"
