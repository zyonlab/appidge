#!/bin/bash
# GitHub runner only: put the signing secrets where scripts/archive-and-notarize.sh expects them.
# Reads SIGNING_P12_BASE64, SIGNING_P12_PASSWORD, PROFILE_APP_BASE64, PROFILE_EXT_BASE64,
# NOTARY_APPLE_ID and NOTARY_APP_SPECIFIC_PASSWORD from the environment. Never prints them.
set -euo pipefail
[ "${GITHUB_ACTIONS:-}" = true ] || { echo "this script changes the keychain; run it only on a GitHub runner" >&2; exit 1; }
cd "$(dirname "$0")/.."
umask 077
for name in SIGNING_P12_BASE64 SIGNING_P12_PASSWORD PROFILE_APP_BASE64 PROFILE_EXT_BASE64 NOTARY_APPLE_ID NOTARY_APP_SPECIFIC_PASSWORD; do
  [ -n "${!name:-}" ] || { echo "missing secret: $name" >&2; exit 1; }
done

# Provisioning profiles, under the UUID names Xcode looks for
mkdir -p Signing
profile_field() { security cms -D -i "$1" 2>/dev/null | plutil -extract "$2" raw -; }
for kind in APP EXT; do
  file=Signing/App_DevID.provisionprofile; [ "$kind" = APP ] || file=Signing/Ext_DevID.provisionprofile
  value="PROFILE_${kind}_BASE64"
  printf '%s' "${!value}" | base64 --decode > "$file"
  uuid=$(profile_field "$file" UUID)
  for folder in "$HOME/Library/MobileDevice/Provisioning Profiles" "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"; do
    mkdir -p "$folder"
    cp "$file" "$folder/$uuid.provisionprofile"
  done
done
TEAM=$(profile_field Signing/App_DevID.provisionprofile TeamIdentifier.0)

# Certificate, in a keychain that exists only for this job
KEYCHAIN="$RUNNER_TEMP/signing.keychain-db"
KEYCHAIN_PASSWORD=$(openssl rand -hex 24)
printf '%s' "$SIGNING_P12_BASE64" | base64 --decode > "$RUNNER_TEMP/signing.p12"
security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security set-keychain-settings -lut 7200 "$KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security import "$RUNNER_TEMP/signing.p12" -P "$SIGNING_P12_PASSWORD" -t cert -f pkcs12 -k "$KEYCHAIN" -T /usr/bin/codesign > /dev/null
rm -f "$RUNNER_TEMP/signing.p12"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" > /dev/null
security list-keychains -d user -s "$KEYCHAIN" "$HOME/Library/Keychains/login.keychain-db"

IDENTITY=$(security find-identity -v -p codesigning "$KEYCHAIN" | sed -n 's/.*"\(Developer ID Application: .*\)".*/\1/p' | head -1)
[ -n "$IDENTITY" ] || { echo "the certificate is not a valid Developer ID Application identity" >&2; exit 1; }
# Logs of a public repository are public: hide the holder's name.
echo "::add-mask::$IDENTITY"
NAME=${IDENTITY#Developer ID Application: }
echo "::add-mask::${NAME% (*}"

# Same file as on the release Mac; ignored by git
quote() { printf "'%s'" "${1//\'/\'\\\'\'}"; }
{
  echo "TEAM_ID=$(quote "$TEAM")"
  echo "DEVELOPER_ID_APPLICATION=$(quote "$IDENTITY")"
  echo "APP_BUNDLE_ID=com.appidge.app"
  echo "EXT_BUNDLE_ID=com.appidge.app.ProxyExtension"
  echo "APP_GROUP=group.com.appidge"
  echo "PROFILE_APP=Signing/App_DevID.provisionprofile"
  echo "PROFILE_EXT=Signing/Ext_DevID.provisionprofile"
  echo "NOTARY_APPLE_ID=$(quote "$NOTARY_APPLE_ID")"
  echo "NOTARY_APP_SPECIFIC_PASSWORD=$(quote "$NOTARY_APP_SPECIFIC_PASSWORD")"
} > .env
sh scripts/gen-signing-xcconfig.sh
echo "signing is ready"
