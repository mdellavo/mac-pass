#!/usr/bin/env bash
# Regenerates Support/AppIcon.icns from scripts/make-icon.swift.
set -euo pipefail
cd "$(dirname "$0")/.."
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
swift scripts/make-icon.swift "$WORK/AppIcon.iconset"
iconutil --convert icns --output Support/AppIcon.icns "$WORK/AppIcon.iconset"
echo "Wrote Support/AppIcon.icns"
