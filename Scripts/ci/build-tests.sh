#!/bin/bash
# Builds the app and its tests for the simulator, once, and packs the products for the test jobs.
#
#   Scripts/ci/build-tests.sh <output directory>
#
# Leaves products.tar.zst and build.log there. Fails on a compile error or a new compiler warning.
set -euo pipefail

OUT="$1"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DERIVED="${RUNNER_TEMP:-/tmp}/derived"
PACKAGES="${RUNNER_TEMP:-/tmp}/packages"
mkdir -p "$OUT"
cd "$ROOT"
: > "$OUT/build.log"

# The app may ask for a newer iOS than this Mac has a simulator for. Then the build for the tests, and only that one,
# asks for less.
# shellcheck source=Scripts/ci/simulator.sh
. Scripts/ci/simulator.sh
wanted="$(sed -nE 's/.*IPHONEOS_DEPLOYMENT_TARGET = ([0-9.]+);.*/\1/p' AO3_App_OpenSource.xcodeproj/project.pbxproj \
  | sort -V | tail -1)"
newest="$(newest_ios version)"
target=()
if [ "$(printf '%s\n%s\n' "$wanted" "$newest" | sort -V | tail -1)" != "$newest" ]; then
  echo "::notice::The app asks for iOS $wanted and the newest simulator here has $newest, so the tests are built for that."
  target=("IPHONEOS_DEPLOYMENT_TARGET=$newest")
fi

# Package versions come from Package.resolved and nowhere else: a build that wants another version fails.
# The test that taps through the app has a scheme of its own, which finds the app already built.
status=0
for scheme in AO3_App_OpenSource KudosUITests; do
  [ "$status" -ne 0 ] || xcodebuild build-for-testing \
    -project AO3_App_OpenSource.xcodeproj -scheme "$scheme" \
    -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$DERIVED" -clonedSourcePackagesDirPath "$PACKAGES" \
    -onlyUsePackageVersionsFromResolvedFile -skipPackagePluginValidation -skipMacroValidation \
    ARCHS=arm64 CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM= COMPILER_INDEX_STORE_ENABLE=NO \
    ${target[@]+"${target[@]}"} >> "$OUT/build.log" 2>&1 || status=$?
done
if [ "$status" -ne 0 ]; then
  grep -E "(error|fatal error): " "$OUT/build.log" | sort -u | head -80 | sed 's/^/::error::/' || true
  # An error inside a macro names only the macro; the lines after it show where that is.
  grep -A14 -E "^macro expansion .*error: " "$OUT/build.log" | cut -c1-240 | head -120 || true
  tail -25 "$OUT/build.log"
  exit "$status"
fi
git diff --exit-code -- AO3_App_OpenSource.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved

python3 Scripts/ci/compiler_warnings.py check "$OUT/build.log" "$ROOT"

products="$DERIVED/Build/Products"
ls "$products"/*.xctestrun > /dev/null
du -sh "$products"
tar -C "$DERIVED/Build" --exclude '*.swiftmodule' --exclude '*.o' --exclude '*.a' --exclude '*.dSYM' \
  -cf - Products | zstd -q -T0 -3 -o "$OUT/products.tar.zst" --force
ls -lh "$OUT/products.tar.zst"
