#!/bin/bash
# Runs one share of the tests from a build that Scripts/ci/build-tests.sh packed, on a simulator made for it.
#
#   Scripts/ci/run-tests.sh <products.tar.zst> <output directory> <share>
#
# A share is a number from Scripts/ci/shares.txt, `rest` (every suite no share names, so a new suite always runs
# somewhere), or one of the two that Scripts/ci/run-integration.sh starts, once its made-up AO3 answers:
# `integration` and `screen` (KudosUITests, which taps through the finished app).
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
cd "$ROOT"
mkdir -p "$OUT" "$WORK"
step() { echo "$(date -u +%T) $1"; }

[ -d "$WORK/Products" ] || zstd -q -d -c "$PRODUCTS" | tar -C "$WORK" -xf -
scheme=AO3_App_OpenSource
[ "$SHARE" != screen ] || scheme=KudosUITests
xctestrun="$(ls "$WORK"/Products/"$scheme"_*.xctestrun)"

udid="${KUDOS_CI_UDID:-}"
if [ -z "$udid" ]; then
  # shellcheck source=Scripts/ci/simulator.sh
  . Scripts/ci/simulator.sh
  new_simulator "Kudos CI $SHARE"
fi

if [ "$SHARE" != integration ] && [ "$SHARE" != screen ]; then
  # The case-fold tests need a case-sensitive volume inside the app's container (Scripts/test-casefold-fonts.sh).
  app="$(ls -d "$WORK"/Products/Debug-iphonesimulator/Kudos.app)"
  xcrun simctl install "$udid" "$app"
  container="$(xcrun simctl get_app_container "$udid" com.cidy02.Kudos data)"
  mount="$container/Library/Application Support/KudosCaseSensitiveFonts"
  mkdir -p "$mount"
  hdiutil create -quiet -size 64m -fs 'Case-sensitive APFS' -volname KudosCaseSensitiveFonts -type UDIF "$WORK/fonts.dmg"
  hdiutil attach -quiet -noverify -nobrowse -mountpoint "$mount" "$WORK/fonts.dmg"
  touch "$mount/.kudos-case-sensitive-fonts"
fi

select=()
others="$(grep -vE '^(#|$)' Scripts/ci/shares.txt | awk '{print $2}')"
case "$SHARE" in
  integration) select+=("-only-testing:KudosTests/$INTEGRATION") ;;
  screen) select+=("-only-testing:KudosUITests") ;;
  rest)
    select+=("-skip-testing:KudosTests/$INTEGRATION" "-skip-testing:KudosTests/PreservedWorkTests") # LAB: a suite nobody runs
    for suite in $others; do select+=("-skip-testing:KudosTests/$suite"); done ;;
  *)
    for suite in $(grep -vE '^(#|$)' Scripts/ci/shares.txt | awk -v share="$SHARE" '$1 == share {print $2}'); do
      select+=("-only-testing:KudosTests/$suite")
    done
    [ ${#select[@]} -gt 0 ] || { echo "::error::no share $SHARE in Scripts/ci/shares.txt"; exit 64; } ;;
esac

run() { xcodebuild test-without-building -xctestrun "$xctestrun" -destination "id=$udid" "$@"; }

step "ready to test"
listed=()
if [ "$SHARE" = rest ] || [ "$SHARE" = screen ]; then
  run -enumerate-tests -test-enumeration-style flat -test-enumeration-format json \
    -test-enumeration-output-path "$OUT/listed.json" > "$OUT/list.log" 2>&1 || { tail -30 "$OUT/list.log"; exit 1; }
  listed=(--listed "$OUT/listed.json")
fi

step "testing"
status=0
run "${select[@]}" -parallel-testing-enabled NO -resultBundlePath "$OUT/$SHARE.xcresult" \
  -test-timeouts-enabled YES -maximum-test-execution-time-allowance 900 > "$OUT/test-$SHARE.log" 2>&1 || status=$?
step "reading the results"
if ! xcrun xcresulttool get test-results tests --path "$OUT/$SHARE.xcresult" --format json > "$WORK/tests.json"; then
  echo "::error::$SHARE left no readable result bundle (xcodebuild ended with $status)"
  tail -40 "$OUT/test-$SHARE.log"
  exit 1
fi
python3 Scripts/ci/results.py collect --job "$SHARE" --commit "$(git rev-parse HEAD)" --tests "$WORK/tests.json" \
  --log "$OUT/test-$SHARE.log" --exit "$status" ${listed[@]+"${listed[@]}"} --out "$OUT/results-$SHARE.json" || bad=1
echo "LAB-START $SHARE"
python3 -c 'import json,sys; print(json.dumps({k:[v["seconds"],v["result"],v.get("why","")[:300]] for k,v in json.load(open(sys.argv[1]))["tests"].items() if v["seconds"]>1 or v["result"]!="Passed"}))' "$OUT/results-$SHARE.json" | gzip -9 | base64 -b 4000
echo "LAB-END $SHARE"
if [ -n "${bad:-}" ]; then grep -E "error:|Fatal|crash|issue at" "$OUT/test-$SHARE.log" | cut -c1-900 | sort -u | head -60 || true; fi
exit "${bad:-0}"
