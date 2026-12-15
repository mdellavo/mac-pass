#!/usr/bin/env bash
# Regenerates the screenshots and GIFs in docs/images from a demo store with fake data.
# Uses a debug build with its own bundle id, so your Pass for macOS settings are not touched.
#
# Usage: scripts/capture-screenshots.sh [output-dir]   (default: docs/images)
# PASS_MACOS_DEMO_ALL_SETTINGS=1 also saves every Settings tab as settings-<tab>.png, to review them.
#
# With PASS_MACOS_DEMO_SCENARIO=watch-check it instead checks how the app follows changes made
# to the store on disk (renames, edits, deletions), prints PASS/FAIL lines and exits non-zero on
# a failure. No images are written. PASS_MACOS_DEMO_SCENARIO=edit-check does the same for
# renaming, moving, deleting, new folders, commit, push and pull, and saves edit-tree.png.
# PASS_MACOS_DEMO_SCENARIO=lock-check checks unlocking with Touch ID (answered by the script) and
# that nothing decrypts while locked, and saves lock-check.png. PASS_MACOS_DEMO_SCENARIO=health-check
# checks the health report, screen capture protection, and (online: the Have I Been Pwned range API
# and github.com, with the demo's made-up passwords) the breach check and site icons.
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
APP="$WORK/PassForMacOSDemo.app"
cp -R "dist/Pass for macOS.app" "$APP"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier io.github.mdellavo.pass-macos.demo" "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" 2>/dev/null
defaults delete io.github.mdellavo.pass-macos.demo 2>/dev/null || true

STATUS=0
GNUPGHOME="$WORK/gnupg" PASSWORD_STORE_DIR="$WORK/store" PASS_MACOS_DEMO_OUTPUT="$OUT" \
  "$APP/Contents/MacOS/PassForMacOS" || STATUS=$?
defaults delete io.github.mdellavo.pass-macos.demo 2>/dev/null || true
[[ -n "${PASS_MACOS_DEMO_SCENARIO:-}" ]] || ls -lh "$OUT"
exit $STATUS
