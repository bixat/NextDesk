#!/usr/bin/env bash
# Packages build/macos/Build/Products/Release/NextDesk.app into a DMG.
#
# With these environment variables set, it also signs the app with a
# Developer ID certificate (hardened runtime), then notarizes and staples the
# DMG so Gatekeeper opens it without warnings and macOS keeps the user's
# Accessibility and Screen Recording permissions across updates:
#
#   MACOS_CERTIFICATE          base64 of the "Developer ID Application" .p12
#   MACOS_CERTIFICATE_PASSWORD password of the .p12
#   APPLE_ID                   Apple ID email used for notarization
#   APPLE_APP_PASSWORD         app-specific password for that Apple ID
#   APPLE_TEAM_ID              10-character team id
#
# Without them it builds an unsigned DMG and says so.
#
# Usage: installer/package_macos.sh <output.dmg>
set -euo pipefail

OUT="${1:?usage: package_macos.sh <output.dmg>}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/macos/Build/Products/Release/NextDesk.app"
ENTITLEMENTS="$ROOT/macos/Runner/Release.entitlements"

[[ -d "$APP" ]] || { echo "Missing $APP. Run: flutter build macos --release" >&2; exit 1; }

SIGN=false
if [[ -n "${MACOS_CERTIFICATE:-}" && -n "${MACOS_CERTIFICATE_PASSWORD:-}" ]]; then
  SIGN=true
fi

TMP="${RUNNER_TEMP:-$(mktemp -d)}"

if $SIGN; then
  echo "Importing signing certificate"
  KEYCHAIN="$TMP/nextdesk-signing.keychain-db"
  KEYCHAIN_PASSWORD="$(openssl rand -hex 16)"
  CERT="$TMP/certificate.p12"
  echo "$MACOS_CERTIFICATE" | base64 --decode > "$CERT"
  security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
  security set-keychain-settings -lut 21600 "$KEYCHAIN"
  security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
  security import "$CERT" -P "$MACOS_CERTIFICATE_PASSWORD" -A -t cert -f pkcs12 -k "$KEYCHAIN"
  security set-key-partition-list -S apple-tool:,apple: -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
  # Search the signing keychain first, keep the existing ones, and put the list
  # back and delete the keychain on exit, so a local run leaves nothing behind.
  ORIGINAL_KEYCHAINS=()
  while IFS= read -r kc; do
    ORIGINAL_KEYCHAINS+=("$kc")
  done < <(security list-keychains -d user | sed -E 's/^[[:space:]]*"(.*)"$/\1/')
  cleanup_keychain() {
    security list-keychains -d user -s "${ORIGINAL_KEYCHAINS[@]}" || true
    security delete-keychain "$KEYCHAIN" 2>/dev/null || true
  }
  trap cleanup_keychain EXIT
  security list-keychains -d user -s "$KEYCHAIN" "${ORIGINAL_KEYCHAINS[@]}"
  rm -f "$CERT"
  IDENTITY="$(security find-identity -v -p codesigning "$KEYCHAIN" \
    | grep 'Developer ID Application' | head -1 | awk -F'"' '{print $2}')"
  [[ -n "$IDENTITY" ]] || { echo "No 'Developer ID Application' identity in the certificate" >&2; exit 1; }
  echo "Signing with: $IDENTITY"

  sign() {
    codesign --force --timestamp --options runtime --sign "$IDENTITY" "$@"
  }
  # Inside out: nested code first, then the app with its entitlements.
  while IFS= read -r -d '' item; do
    sign "$item"
  done < <(find "$APP/Contents/Frameworks" -depth \( -name '*.dylib' -o -name '*.framework' \) -print0)
  sign --entitlements "$ENTITLEMENTS" "$APP"
  codesign --verify --deep --strict --verbose=2 "$APP"
else
  echo "::warning::No signing certificate configured: building an UNSIGNED DMG." \
    "Users will see Gatekeeper warnings and must re-grant Accessibility after updates." \
    "See installer/package_macos.sh for the secrets to add."
fi

echo "Creating DMG"
rm -f "$OUT"
STAGE="$TMP/dmg-stage"
rm -rf "$STAGE" && mkdir -p "$STAGE"
ditto "$APP" "$STAGE/NextDesk.app"          # ditto keeps signatures intact
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Next Desk" -srcfolder "$STAGE" -ov -format UDZO "$OUT" >/dev/null
rm -rf "$STAGE"

if $SIGN; then
  sign "$OUT"
  if [[ -n "${APPLE_ID:-}" && -n "${APPLE_APP_PASSWORD:-}" && -n "${APPLE_TEAM_ID:-}" ]]; then
    echo "Notarizing (this can take a few minutes)"
    xcrun notarytool submit "$OUT" --apple-id "$APPLE_ID" \
      --password "$APPLE_APP_PASSWORD" --team-id "$APPLE_TEAM_ID" --wait
    xcrun stapler staple "$OUT"
    xcrun stapler validate "$OUT"
  else
    echo "::warning::Signed but NOT notarized: set APPLE_ID, APPLE_APP_PASSWORD and APPLE_TEAM_ID."
  fi
fi

echo "Done: $OUT"
