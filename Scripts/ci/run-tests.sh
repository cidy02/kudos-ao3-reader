#!/bin/bash
# Runs one share of the tests from a build that Scripts/ci/build-tests.sh packed, on a simulator made for it.
#
#   Scripts/ci/run-tests.sh <products.tar.zst> <output directory> <share>
#
# A share is a number from Scripts/ci/shares.txt, `rest` (every suite no share names, so a new suite always runs
# somewhere), or `integration` (Scripts/ci/run-integration.sh starts the made-up AO3 first).
#
# The simulator is new for every run (lesson O66: a store left by an earlier run once broke the next one), tests
# run one at a time (Scripts/test.sh says why), and the verdict comes from the result bundle (results.py).
set -euo pipefail

PRODUCTS="$1"
OUT="$2"
SHARE="$3"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="${RUNNER_TEMP:-/tmp}/kudos-tests"
INTEGRATION=IntegrationSuites
DEVICE="${KUDOS_CI_DEVICE:-iPhone 17}"
cd "$ROOT"
mkdir -p "$OUT" "$WORK"

zstd -q -d -c "$PRODUCTS" | tar -C "$WORK" -xf -
xctestrun="$(ls "$WORK"/Products/*.xctestrun)"

if [ -z "${KUDOS_CI_UDID:-}" ]; then
  runtime="$(xcrun simctl list runtimes -j | jq -r '[.runtimes[] | select(.isAvailable and (.name | startswith("iOS")))]
    | max_by([(.version | split(".") | map(tonumber)), -(.identifier | length)]) | .identifier')"
  KUDOS_CI_UDID="$(xcrun simctl create "Kudos CI $SHARE" "$DEVICE" "$runtime")"
  echo "$DEVICE on $runtime"
  xcrun simctl bootstatus "$KUDOS_CI_UDID" -b > /dev/null
fi
udid="$KUDOS_CI_UDID"

# The case-fold tests need a case-sensitive volume inside the app's container (Scripts/test-casefold-fonts.sh).
app="$(ls -d "$WORK"/Products/Debug-iphonesimulator/Kudos.app)"
xcrun simctl install "$udid" "$app"
container="$(xcrun simctl get_app_container "$udid" com.cidy02.Kudos data)"
mount="$container/Library/Application Support/KudosCaseSensitiveFonts"
mkdir -p "$mount"
hdiutil create -quiet -size 64m -fs 'Case-sensitive APFS' -volname KudosCaseSensitiveFonts -type UDIF "$WORK/fonts.dmg"
hdiutil attach -quiet -noverify -nobrowse -mountpoint "$mount" "$WORK/fonts.dmg"
touch "$mount/.kudos-case-sensitive-fonts"

select=()
others="$(grep -vE '^(#|$)' Scripts/ci/shares.txt | awk '{print $2}')"
case "$SHARE" in
  integration) select+=("-only-testing:KudosTests/$INTEGRATION") ;;
  rest)
    select+=("-skip-testing:KudosTests/$INTEGRATION")
    for suite in $others; do select+=("-skip-testing:KudosTests/$suite"); done ;;
  *)
    for suite in $(grep -vE '^(#|$)' Scripts/ci/shares.txt | awk -v share="$SHARE" '$1 == share {print $2}'); do
      select+=("-only-testing:KudosTests/$suite")
    done
    [ ${#select[@]} -gt 0 ] || { echo "::error::no share $SHARE in Scripts/ci/shares.txt"; exit 64; } ;;
esac

run() { xcodebuild test-without-building -xctestrun "$xctestrun" -destination "id=$udid" "$@"; }

listed=()
if [ "$SHARE" = rest ]; then
  run -enumerate-tests -test-enumeration-style flat -test-enumeration-format json \
    -test-enumeration-output-path "$OUT/listed.json" > "$OUT/list.log" 2>&1 || { tail -30 "$OUT/list.log"; exit 1; }
  listed=(--listed "$OUT/listed.json")
fi

status=0
run "${select[@]}" -parallel-testing-enabled NO -resultBundlePath "$OUT/$SHARE.xcresult" \
  -test-timeouts-enabled YES -maximum-test-execution-time-allowance 900 > "$OUT/test-$SHARE.log" 2>&1 || status=$?
if ! xcrun xcresulttool get test-results tests --path "$OUT/$SHARE.xcresult" --format json > "$WORK/tests.json"; then
  echo "::error::$SHARE left no readable result bundle (xcodebuild ended with $status)"
  tail -40 "$OUT/test-$SHARE.log"
  exit 1
fi
python3 Scripts/ci/results.py collect --job "$SHARE" --commit "$(git rev-parse HEAD)" --tests "$WORK/tests.json" \
  --log "$OUT/test-$SHARE.log" --exit "$status" ${listed[@]+"${listed[@]}"} --out "$OUT/results-$SHARE.json" || bad=1
head -c 1500 "$OUT/listed.json" 2>/dev/null || true # BOOTSTRAP
jq -c '.testNodes[0]' "$WORK/tests.json" | head -c 2500 # BOOTSTRAP
echo TIMES-START; jq -r '.tests | to_entries[] | "\(.value.seconds) \(.value.result) \(.key)"' "$OUT/results-$SHARE.json" | gzip -9 | base64 -b 4000; echo TIMES-END # BOOTSTRAP
exit ${bad:-0} # BOOTSTRAP
