#!/usr/bin/env bash
# Builds dist/MacPass.app from the Swift package.
# Usage: scripts/build-app.sh [debug|release]
# Signs ad hoc with the hardened runtime. Developer ID signing and notarization come in M5.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

swift build -c "$CONFIG" --product MacPass
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

APP=dist/MacPass.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/MacPass" "$APP/Contents/MacOS/MacPass"
cp Support/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - --options runtime "$APP"

echo "Built $APP"
