#!/usr/bin/env bash
# Builds dist/Pass for macOS.app from the Swift package.
#
# Usage: scripts/build-app.sh [debug|release]
# Environment:
#   VERSION=1.2.3     sets CFBundleShortVersionString (default: from Support/Info.plist)
#   BUILD_NUMBER=42   sets CFBundleVersion
#   UNIVERSAL=1       builds for both arm64 and x86_64
#   SIGN_IDENTITY=…   codesigning identity (default "-", ad hoc). Release builds use
#                     "Developer ID Application: …"; see scripts/release.sh.
set -euo pipefail
cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

ARCH_FLAGS=()
if [[ "${UNIVERSAL:-0}" == "1" ]]; then ARCH_FLAGS=(--arch arm64 --arch x86_64); fi

swift build -c "$CONFIG" --product PassForMacOS ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"})"

APP="dist/Pass for macOS.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/PassForMacOS" "$APP/Contents/MacOS/PassForMacOS"
cp Support/Info.plist "$APP/Contents/Info.plist"
cp Support/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
if [[ -n "${VERSION:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION#v}" "$APP/Contents/Info.plist"
fi
if [[ -n "${BUILD_NUMBER:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
fi

# Hardened runtime is required for notarization. Pass for macOS needs no entitlements:
# it is not sandboxed, and launching gpg/pass/git is allowed under the hardened runtime.
codesign --force --timestamp=none --options runtime --sign "${SIGN_IDENTITY:--}" "$APP"

echo "Built $APP"
