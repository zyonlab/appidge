#!/bin/bash
# Run by the owner on the release Mac: store the signing secrets, encrypted, in GitHub's "release" environment.
# First export the "Developer ID Application" certificate with its private key from Keychain Access as a .p12 file.
# Usage: scripts/upload-signing-secrets.sh path/to/certificate.p12
# The Sparkle update key is never uploaded.
set -euo pipefail
cd "$(dirname "$0")/.."
P12=${1:?"usage: scripts/upload-signing-secrets.sh path/to/certificate.p12"}
[ -f "$P12" ] || { echo "no such file: $P12" >&2; exit 1; }
[ -f .env ] || { echo "missing .env" >&2; exit 1; }
REPO=zyonlab/appidge
set -a; . ./.env; set +a
: "${PROFILE_APP:?}" "${PROFILE_EXT:?}" "${NOTARY_APPLE_ID:?}" "${NOTARY_APP_SPECIFIC_PASSWORD:?}"
gh api "repos/$REPO/environments/release" --jq '.protection_rules[].type' | grep -qx required_reviewers \
  || { echo "the release environment does not ask for approval yet; nothing was uploaded" >&2; exit 1; }

read -rsp "Password you chose for the .p12 file: " P12_PASSWORD; echo
[ -n "$P12_PASSWORD" ] || { echo "the .p12 file needs a password" >&2; exit 1; }
put() { gh secret set "$1" --env release --repo "$REPO"; } # value comes from standard input
base64 -i "$P12" | tr -d '\n' | put SIGNING_P12_BASE64
printf '%s' "$P12_PASSWORD" | put SIGNING_P12_PASSWORD
base64 -i "$PROFILE_APP" | tr -d '\n' | put PROFILE_APP_BASE64
base64 -i "$PROFILE_EXT" | tr -d '\n' | put PROFILE_EXT_BASE64
printf '%s' "$NOTARY_APPLE_ID" | put NOTARY_APPLE_ID
printf '%s' "$NOTARY_APP_SPECIFIC_PASSWORD" | put NOTARY_APP_SPECIFIC_PASSWORD
echo "Done. You can delete $P12 now; the certificate stays in your keychain."
