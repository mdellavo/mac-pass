#!/usr/bin/env bash
# Builds a universal Pass for macOS, then writes dist/pass-macos-<version>.zip and a matching
# Homebrew cask at dist/pass-macos.rb.
#
# Usage: scripts/release.sh 1.0.0
#
# Signed release (Apple Developer Program membership):
#   SIGN_IDENTITY     e.g. "Developer ID Application: Your Name (TEAMID)"
#   and one way to authenticate notarytool:
#   NOTARY_PROFILE    a keychain profile made with: xcrun notarytool store-credentials
#   or NOTARY_KEY_PATH, NOTARY_KEY_ID, NOTARY_ISSUER   an App Store Connect API key (CI)
#
# Without SIGN_IDENTITY it makes an unsigned release instead: the app is only ad-hoc signed,
# so macOS blocks its first launch until the user clicks Open Anyway, and the cask's caveats
# say so. That is fine for a personal tap, but not for homebrew/cask.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?usage: scripts/release.sh <version>}"
VERSION="${VERSION#v}"
APP="dist/Pass for macOS.app"
ZIP="dist/pass-macos-$VERSION.zip"
SIGNED=0
[[ -n "${SIGN_IDENTITY:-}" ]] && SIGNED=1

if [[ $SIGNED == 1 ]]; then
  if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    NOTARY_AUTH=(--keychain-profile "$NOTARY_PROFILE")
  elif [[ -n "${NOTARY_KEY_PATH:-}" ]]; then
    NOTARY_AUTH=(--key "$NOTARY_KEY_PATH" --key-id "${NOTARY_KEY_ID:?}" --issuer "${NOTARY_ISSUER:?}")
  else
    echo "Set NOTARY_PROFILE, or NOTARY_KEY_PATH, NOTARY_KEY_ID and NOTARY_ISSUER" >&2
    exit 1
  fi
else
  echo "SIGN_IDENTITY is not set: making an unsigned (ad-hoc signed) release." >&2
fi

VERSION="$VERSION" BUILD_NUMBER="${BUILD_NUMBER:-$(git rev-list --count HEAD)}" UNIVERSAL=1 \
  SIGN_IDENTITY="${SIGN_IDENTITY:--}" scripts/build-app.sh release

rm -f "$ZIP"
if [[ $SIGNED == 1 ]]; then
  # Re-sign with a secure timestamp (required for notarization).
  codesign --force --timestamp --options runtime --sign "$SIGN_IDENTITY" "$APP"
  codesign --verify --strict --verbose=2 "$APP"
  ditto -c -k --keepParent "$APP" "$ZIP"
  echo "Submitting to Apple's notary service…"
  xcrun notarytool submit "$ZIP" "${NOTARY_AUTH[@]}" --wait
  xcrun stapler staple "$APP"
  spctl --assess --type execute --verbose "$APP"
  rm -f "$ZIP" # re-zip so the download carries the stapled ticket
else
  codesign --verify --strict --verbose=2 "$APP"
fi
ditto -c -k --keepParent "$APP" "$ZIP"
SHA256="$(shasum -a 256 "$ZIP" | awk '{print $1}')"

# The cask: the unsigned note goes in place of the @UNSIGNED_NOTE@ line, or the line is dropped.
awk -v version="$VERSION" -v sha="$SHA256" -v signed="$SIGNED" '
  /@UNSIGNED_NOTE@/ {
    if (!signed) while ((getline line < "packaging/unsigned-note.txt") > 0) print (line == "" ? "" : "    " line)
    next
  }
  { gsub(/@VERSION@/, version); gsub(/@SHA256@/, sha); print }
' packaging/pass-macos.rb.template > dist/pass-macos.rb

echo "Release: $ZIP ($([[ $SIGNED == 1 ]] && echo "signed and notarized" || echo "unsigned"))"
echo "SHA-256: $SHA256"
echo "Cask:    dist/pass-macos.rb (copy to Casks/ in your tap)"
