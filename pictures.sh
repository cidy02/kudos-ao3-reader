#!/bin/bash
# Builds the checked-out app (src) and the picture walk, then takes the batches of plan.json. Everything goes to the
# log: artifacts can't be read from where the pictures are used.
set -uo pipefail
TOOL="$(cd ../tool && pwd)"; PLAN="$RUNNER_TEMP/plan.json"
jq --arg j "$JOB" '.jobs[] | select(.name == $j)' "$TOOL/plan.json" > "$PLAN"
OUT="$RUNNER_TEMP/out"; DERIVED="$RUNNER_TEMP/derived"; PACKAGES="$RUNNER_TEMP/packages"
FIXTURES="$PWD/KudosTests/Fixtures"
mkdir -p "$OUT"
step() { echo "=== $(date -u +%T) $1"; }
git log -1 --format='target %H %s'
git apply "$TOOL/pictures/uitests-target.patch" && git apply "$TOOL/pictures/demo.patch" || exit 1
mkdir -p KudosUITests && cp "$TOOL"/pictures/*.swift KudosUITests/

ui=(-project AO3_App_OpenSource.xcodeproj -scheme KudosUITests -clonedSourcePackagesDirPath "$PACKAGES"
  -skipPackagePluginValidation -skipMacroValidation ARCHS=arm64 CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM=
  COMPILER_INDEX_STORE_ENABLE=NO -derivedDataPath "$DERIVED")
step "building"
if ! xcodebuild build-for-testing -destination 'generic/platform=iOS Simulator' "${ui[@]}" > "$OUT/build.log" 2>&1; then
  grep -E "(error|fatal error): " "$OUT/build.log" | sort -u | head -60; tail -3 "$OUT/build.log"; exit 1
fi
tail -2 "$OUT/build.log"

emit() { echo "FILE-START $(basename "$1") $(wc -c < "$1" | tr -d ' ')"; base64 -b 4000 -i "$1"; echo "FILE-END"; }

runtime="$(xcrun simctl list runtimes -j | jq -r '[.runtimes[] | select(.isAvailable and (.name | startswith("iOS")))]
  | max_by([(.version | split(".") | map(tonumber)), -(.identifier | length)]) | .identifier')"
echo "runtime $runtime"
last=""; udid=""
count="$(jq '.batches | length' "$PLAN")"
for ((i = 0; i < count; i++)); do
  name="$(jq -r ".batches[$i].name" "$PLAN")"; device="$(jq -r ".batches[$i].device // \"iPhone 17\"" "$PLAN")"
  sim="$(jq -r ".batches[$i].sim // \"main\"" "$PLAN")"; size="$(jq -r ".batches[$i].size // \"large\"" "$PLAN")"
  record="$(jq -r ".batches[$i].record // false" "$PLAN")"
  if [ "$sim" != "$last" ]; then
    [ -z "$udid" ] || xcrun simctl shutdown "$udid" || true
    udid="$(cat "$OUT/sim-$sim" 2> /dev/null)" || udid=""
    if [ -z "$udid" ]; then
      udid="$(xcrun simctl create "Pictures $sim" "$device" "$runtime")" || {
        udid="$(xcrun simctl list devices available -j | jq -r --arg m "$device" '[.devices | to_entries[] | .value[] | select(.name == $m)] | last | .udid')"; }
      echo "$udid" > "$OUT/sim-$sim"
    fi
    xcrun simctl boot "$udid" 2> /dev/null; xcrun simctl bootstatus "$udid" -b > /dev/null
    xcrun simctl status_bar "$udid" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3 || true
    last="$sim"
  fi
  xcrun simctl ui "$udid" content_size "$size" || true
  xcrun simctl ui "$udid" appearance "$(jq -r ".batches[$i].appearance // \"light\"" "$PLAN")" || true
  dir="$OUT/$name"; mkdir -p "$dir"
  jq --arg f "$FIXTURES" ".batches[$i].captures | map(.args |= map(if . == \"FIXTURES\" then \$f else . end))" "$PLAN" > "$OUT/$name.json"
  step "batch $name on $device, $size: $(jq length "$OUT/$name.json") screens"
  if [ "$record" = true ]; then
    xcrun simctl io "$udid" recordVideo --codec h264 --force "$OUT/$name.mp4" > /dev/null 2>&1 & recorder=$!; sleep 2
  fi
  # A dozen at a time. After a screen that hangs or ends the app, the rest goes on with the one behind it.
  total="$(jq length "$OUT/$name.json")"; from=0
  while [ "$from" -lt "$total" ]; do
    part="$OUT/$name-$from"
    jq ".[$from:$((from + 12))]" "$OUT/$name.json" > "$part.json"; asked="$(jq length "$part.json")"
    TEST_RUNNER_CAPTURES="$part.json" TEST_RUNNER_OUT="$dir" xcodebuild test-without-building \
      -destination "id=$udid" "${ui[@]}" -parallel-testing-enabled NO -test-timeouts-enabled NO \
      -resultBundlePath "$part.xcresult" > "$part.log" 2>&1 || echo "xcodebuild says $? for $name from $from"
    cat "$part.log" >> "$OUT/$name.log"
    taken="$(grep -c '^NOTE took' "$part.log")" || taken=0
    [ "$taken" -ge "$asked" ] || echo "stopped at $(jq -r ".[$taken].name" "$part.json")"
    from=$((from + (taken < asked ? taken + 1 : asked)))
  done
  if [ "$record" = true ]; then kill -INT "$recorder"; wait "$recorder" || true; fi
  grep -E "^NOTE |error: -\[|Test Case.*(passed|failed)|crashed" "$OUT/$name.log" | cut -c1-1500 | head -200
  sed -n '/TREE-START/,/TREE-END/p' "$OUT/$name.log" | cut -c1-220 | head -900
  for file in "$dir"/*.png; do
    [ -f "$file" ] || continue
    sips -Z 1500 -s format jpeg -s formatOptions 62 "$file" --out "${file%.png}.jpg" > /dev/null
    mv "${file%.png}.jpg" "$dir/$name--$(basename "${file%.png}").jpg"
    emit "$dir/$name--$(basename "${file%.png}").jpg"
  done
  if [ "$record" = true ] && [ -f "$OUT/$name.mp4" ]; then
    avconvert --preset Preset960x540 --source "$OUT/$name.mp4" --output "$dir/$name.mp4" --replace > /dev/null 2>&1 \
      || cp "$OUT/$name.mp4" "$dir/$name.mp4"
    emit "$dir/$name.mp4"
  fi
done
[ -z "$udid" ] || xcrun simctl shutdown "$udid" || true
step "done"
