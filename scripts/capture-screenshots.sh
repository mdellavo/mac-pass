#!/usr/bin/env bash
# Regenerates the screenshots and GIFs in docs/images from a demo store with fake data.
# Uses a debug build with its own bundle id, so your MacPass settings are not touched.
#
# Usage: scripts/capture-screenshots.sh [output-dir]   (default: docs/images)
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mkdir -p "${1:-docs/images}" && cd "${1:-docs/images}" && pwd)"
if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

WORK="$(mktemp -d "${DEMO_TMP:-/tmp}/mpdemo.XXXX")"   # keep short: gpg-agent socket path limit
trap 'GNUPGHOME="$WORK/gnupg" gpgconf --kill gpg-agent 2>/dev/null || true; rm -rf "$WORK"' EXIT

scripts/make-demo-store.sh "$WORK" >/dev/null
scripts/build-app.sh debug >/dev/null
APP="$WORK/MacPassDemo.app"
cp -R dist/MacPass.app "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier io.github.mdellavo.macpass.demo" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" 2>/dev/null
defaults delete io.github.mdellavo.macpass.demo 2>/dev/null || true

GNUPGHOME="$WORK/gnupg" PASSWORD_STORE_DIR="$WORK/store" MACPASS_DEMO_OUTPUT="$OUT" \
  "$APP/Contents/MacOS/MacPass"
defaults delete io.github.mdellavo.macpass.demo 2>/dev/null || true
ls -lh "$OUT"
