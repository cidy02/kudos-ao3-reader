#!/bin/bash
# Builds the iPhone app in the configuration that is handed out, for the simulator, and starts it on an older library.
#
#   Scripts/ci/start-released-app.sh <output directory>
#
# Every test runs in a debug build. What only a release build has (the optimiser, no `#if DEBUG`, an `assert` whose
# side effect is gone) would first be seen on somebody's phone.
set -euo pipefail

mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
cd "$(dirname "$0")/../.."
DERIVED="${RUNNER_TEMP:-/tmp}/derived"
# shellcheck source=Scripts/ci/simulator.sh
. Scripts/ci/simulator.sh
for_this_simulator

xcodebuild build \
  -project AO3_App_OpenSource.xcodeproj -scheme AO3_App_OpenSource -configuration Release \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$DERIVED" -clonedSourcePackagesDirPath "${RUNNER_TEMP:-/tmp}/packages" \
  -onlyUsePackageVersionsFromResolvedFile -skipPackagePluginValidation -skipMacroValidation \
  ARCHS=arm64 CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM= COMPILER_INDEX_STORE_ENABLE=NO \
  ${target[@]+"${target[@]}"} > "$OUT/released-app-build.log" 2>&1 || {
  grep -E "(error|fatal error): " "$OUT/released-app-build.log" | sort -u | head -80 | sed 's/^/::error::/' || true
  tail -25 "$OUT/released-app-build.log"
  exit 1
}
Scripts/ci/upgrade/launch-on-older-library.sh "$DERIVED/Build/Products/Release-iphonesimulator/Kudos.app"
