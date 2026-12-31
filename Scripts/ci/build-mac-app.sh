#!/bin/bash
# Builds the Mac app in the configuration that is released, and looks at what the finished app may do.
#
#   Scripts/ci/build-mac-app.sh <output directory>
#
# Signed only for this Mac ("ad hoc": no Apple account here), with the entitlements of a release, so that the product
# half of Scripts/check-macos-release-entitlements.sh has something to look at.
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
# It has to end by itself, and say so: a look that was cut short found nothing wrong either.
codesign --force --sign - "$DERIVED/Build/Products/Release/Kudos.app" # LAB
status=0
Scripts/check-macos-release-entitlements.sh --ad-hoc "$DERIVED/Build/Products/Release/Kudos.app" \
  > "$OUT/entitlements.log" 2>&1 || status=$?
cat "$OUT/entitlements.log"
if [ "$(grep -c '^== codesign ' "$OUT/entitlements.log")" != 2 ] \
  || { [ "$status" = 0 ] && [ "$(tail -n 1 "$OUT/entitlements.log")" != "check-macos-release-entitlements: OK" ]; }
then
  echo "::error::the look at the finished Mac app stopped halfway (it ended with $status)"
  exit 1
elif [ "$status" != 0 ]; then
  echo "::error::the Mac app may do more, or less, than it should (see above)"
  exit 1
fi
