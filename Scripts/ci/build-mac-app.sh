#!/bin/bash
# Builds the Mac app in the configuration that is released, and looks at what the finished app may do.
#
#   Scripts/ci/build-mac-app.sh <output directory>
#
# Signed only for this Mac ("ad hoc": no Apple account here), with the entitlements of a release, so that the product
# half of Scripts/check-macos-release-entitlements.sh has something to look at. That it's signed ad hoc is then the one
# thing it may complain about.
set -euo pipefail

mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
cd "$(dirname "$0")/../.."
DERIVED="${RUNNER_TEMP:-/tmp}/derived"

xcodebuild build \
  -project AO3_App_OpenSource.xcodeproj -scheme AO3_App_OpenSource -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$DERIVED" -clonedSourcePackagesDirPath "${RUNNER_TEMP:-/tmp}/packages" \
  -onlyUsePackageVersionsFromResolvedFile -skipPackagePluginValidation -skipMacroValidation \
  ARCHS=arm64 DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- COMPILER_INDEX_STORE_ENABLE=NO \
  > "$OUT/mac-build.log" 2>&1 || {
  grep -E "(error|fatal error): " "$OUT/mac-build.log" | sort -u | head -80 | sed 's/^/::error::/' || true
  tail -25 "$OUT/mac-build.log"
  exit 1
}
Scripts/check-macos-release-entitlements.sh "$DERIVED/Build/Products/Release/Kudos.app" > "$OUT/entitlements.log" 2>&1 || true
cat "$OUT/entitlements.log"
grep -q '^== codesign' "$OUT/entitlements.log" || { echo "::error::the finished app was never looked at"; exit 1; }
if grep '^FAIL: ' "$OUT/entitlements.log" | grep -v 'still ad-hoc signed'; then
  echo "::error::the Mac app may do more, or less, than it should (see above)"
  exit 1
fi
