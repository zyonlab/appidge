#!/bin/sh
# Build an unsigned trial DMG from the current commit. Needs no certificate, .env or network credentials.
# It only proves that the public source builds into a package: macOS won't load the unsigned network extension.
# Usage: scripts/package-unsigned.sh   → build/unsigned/appidge-unsigned-<commit>.dmg
set -eu
cd "$(dirname "$0")/.."

OUT=build/unsigned
[ -z "$(git status --porcelain)" ] || { echo "uncommitted changes: the package would not match the commit" >&2; exit 1; }
COMMIT=$(git rev-parse --short=12 HEAD)
sh scripts/check-extension-version.sh

rm -rf "$OUT"
mkdir -p "$OUT/dmg"
# The project expects this private file. A stand-in is enough here and never replaces a real one.
# The bundle IDs must be in it: Xcode names the embedded extension from the project settings, not from the command line.
[ -f Config/Signing.xcconfig ] || cat > Config/Signing.xcconfig <<'EOF'
#include "AppConfig.xcconfig"
APP_BUNDLE_IDENTIFIER = com.appidge.app
EXT_BUNDLE_IDENTIFIER = com.appidge.app.ProxyExtension
APP_GROUP_ID = group.com.appidge
EOF

xcodebuild build -quiet -project appidge.xcodeproj -scheme App -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$OUT/derived" -onlyUsePackageVersionsFromResolvedFile \
  CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM= \
  APP_BUNDLE_IDENTIFIER=com.appidge.app EXT_BUNDLE_IDENTIFIER=com.appidge.app.ProxyExtension

APP="$OUT/derived/Build/Products/Release/appidge.app"
[ -d "$APP/Contents/Library/SystemExtensions/com.appidge.app.ProxyExtension.systemextension" ] \
  || { echo "the network extension is missing from the app" >&2; exit 1; }
/usr/bin/ditto "$APP" "$OUT/dmg/appidge.app"
ln -s /Applications "$OUT/dmg/Applications"
DMG="$OUT/appidge-unsigned-$COMMIT.dmg"
hdiutil create -quiet -volname "appidge unsigned $COMMIT" -srcfolder "$OUT/dmg" -ov -format UDZO "$DMG"
rm -rf "$OUT/dmg"
shasum -a 256 "$DMG"
