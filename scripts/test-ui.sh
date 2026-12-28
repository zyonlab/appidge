#!/usr/bin/env bash
# UI tests: drive the real screens in windows that are never shown. No signing, no system extension.
# The host gets its own bundle id, so it can't read or change the settings of an installed appidge.
# Usage: scripts/test-ui.sh [extra xcodebuild arguments]
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export TEST_RUNNER_APPIDGE_UI_TESTS=1
exec nice xcodebuild test -project "$ROOT/appidge.xcodeproj" -scheme App -configuration Debug \
  -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "${APPIDGE_UI_DERIVED_DATA:-$ROOT/build/ui-tests}" \
  -testLanguage zh-Hans CODE_SIGNING_ALLOWED=NO \
  APP_BUNDLE_IDENTIFIER=com.appidge.uitests "$@"
