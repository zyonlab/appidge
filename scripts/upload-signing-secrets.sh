#!/bin/bash
# Run by the owner on the release Mac: store the signing secrets, encrypted, in GitHub's "release" environment.
# Takes only the certificate named in .env from the keychain, under a random password, and leaves no file behind.
# macOS shows a dialog that asks for the Mac login password. The Sparkle update key is never uploaded.
# Usage: scripts/upload-signing-secrets.sh
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=zyonlab/appidge
[ -f .env ] || { echo "missing .env" >&2; exit 1; }
set -a; . ./.env; set +a
: "${DEVELOPER_ID_APPLICATION:?}" "${PROFILE_APP:?}" "${PROFILE_EXT:?}" "${NOTARY_APPLE_ID:?}" "${NOTARY_APP_SPECIFIC_PASSWORD:?}"

gh api "repos/$REPO/environments/release" --jq '.protection_rules[].type' | grep -qx required_reviewers \
  || { echo "the release environment does not ask for approval yet; nothing was uploaded" >&2; exit 1; }
HASH=$(security find-identity -v -p codesigning | grep -F "\"$DEVELOPER_ID_APPLICATION\"" | awk '{print $2}' | sort -u)
[ "$(printf '%s\n' "$HASH" | grep -c .)" = 1 ] || { echo "expected exactly one valid certificate for the name in .env" >&2; exit 1; }

echo "1/2 macOS will ask to export the key. Enter your Mac login password and click Allow."
P12_PASSWORD=$(openssl rand -hex 24)
P12=$(P12_PASSWORD="$P12_PASSWORD" swift -suppress-warnings scripts/export-signing-identity.swift "$HASH")
[ -n "$P12" ] || { echo "nothing was exported" >&2; exit 1; }

echo "2/2 Uploading"
put() { gh secret set "$1" --env release --repo "$REPO"; } # value comes from standard input
printf '%s' "$P12" | put SIGNING_P12_BASE64
printf '%s' "$P12_PASSWORD" | put SIGNING_P12_PASSWORD
base64 -i "$PROFILE_APP" | tr -d '\n' | put PROFILE_APP_BASE64
base64 -i "$PROFILE_EXT" | tr -d '\n' | put PROFILE_EXT_BASE64
printf '%s' "$NOTARY_APPLE_ID" | put NOTARY_APPLE_ID
printf '%s' "$NOTARY_APP_SPECIFIC_PASSWORD" | put NOTARY_APP_SPECIFIC_PASSWORD
echo "Done: six secrets stored."
