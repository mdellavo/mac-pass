#!/usr/bin/env bash
# Builds, signs with Developer ID, notarizes and staples Pass for macOS, then writes
# dist/pass-macos-<version>.zip and a matching Homebrew cask at dist/pass-macos.rb.
#
# Usage: scripts/release.sh 1.0.0
#
# Requires (Apple Developer Program membership):
#   SIGN_IDENTITY     e.g. "Developer ID Application: Your Name (TEAMID)"
# and one way to authenticate notarytool:
#   NOTARY_PROFILE    a keychain profile made with: xcrun notarytool store-credentials
#   or NOTARY_KEY_PATH, NOTARY_KEY_ID, NOTARY_ISSUER   an App Store Connect API key (CI)
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version>}"
VERSION="${VERSION#v}"
: "${SIGN_IDENTITY:?set SIGN_IDENTITY to your Developer ID Application identity}"

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  NOTARY_AUTH=(--keychain-profile "$NOTARY_PROFILE")
elif [[ -n "${NOTARY_KEY_PATH:-}" ]]; then
  NOTARY_AUTH=(--key "$NOTARY_KEY_PATH" --key-id "${NOTARY_KEY_ID:?}" --issuer "${NOTARY_ISSUER:?}")
else
  echo "Set NOTARY_PROFILE, or NOTARY_KEY_PATH, NOTARY_KEY_ID and NOTARY_ISSUER" >&2
  exit 1
fi

VERSION="$VERSION" BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD)}" UNIVERSAL=1 \
  SIGN_IDENTITY="$SIGN_IDENTITY" scripts/build-app.sh release
# Re-sign with a secure timestamp (required for notarization).
codesign --force --timestamp --options runtime --sign "$SIGN_IDENTITY" "dist/Pass for macOS.app"
codesign --verify --strict --verbose=2 "dist/Pass for macOS.app"

ZIP="dist/pass-macos-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "dist/Pass for macOS.app" "$ZIP"

echo "Submitting to Apple's notary service…"
xcrun notarytool submit "$ZIP" "${NOTARY_AUTH[@]}" --wait
xcrun stapler staple "dist/Pass for macOS.app"
spctl --assess --type execute --verbose "dist/Pass for macOS.app"

# Re-zip so the download carries the stapled ticket.
rm -f "$ZIP"
ditto -c -k --keepParent "dist/Pass for macOS.app" "$ZIP"
SHA256="$(shasum -a 256 "$ZIP" | awk '{print $1}')"

sed -e "s/@VERSION@/$VERSION/g" -e "s/@SHA256@/$SHA256/g" packaging/pass-macos.rb.template > dist/pass-macos.rb
echo "Release: $ZIP"
echo "SHA-256: $SHA256"
echo "Cask:    dist/pass-macos.rb (copy to Casks/ in your tap)"
