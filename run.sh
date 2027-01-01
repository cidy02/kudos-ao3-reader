#!/bin/bash
# One target of targets.json, from inside the checked-out app (src). Everything worth knowing goes to the log:
# artifacts can't be read from where the branches are worked on.
#
#   kind    ios (build, run the tests) | mac (build the Mac app) | mutate (build, then each patch of a set)
#           mactest (build the Mac app and its tests, run the suites: the whole set was never written for the Mac)
#           touch (build the app and touch/HomeDrawerTouchTests.swift, run them on a simulator, keep the pictures)
#   suites  optional: only these suites
#   devices optional: simulator models, default ["iPhone 17"]
#   minimum optional: an IPHONEOS_DEPLOYMENT_TARGET for the test build, for a branch whose minimum is newer
#           than the newest simulator. The branch's own minimum is compiled first.
#   runtime optional: an iOS runtime to download before testing
#   patches optional: folder under mutations/
set -uo pipefail
get() { jq -r "$1 // empty" <<< "$TARGET"; }
KIND="$(get .kind)"
OUT="$RUNNER_TEMP/out"
DERIVED="$RUNNER_TEMP/derived"
PACKAGES="$RUNNER_TEMP/packages"
TOOL="$(cd ../tool && pwd)"
mkdir -p "$OUT"
step() { echo "=== $(date -u +%T) $1"; }
git log -1 --format='target %H %s'

common=(-project AO3_App_OpenSource.xcodeproj -scheme AO3_App_OpenSource
  -clonedSourcePackagesDirPath "$PACKAGES" -skipPackagePluginValidation -skipMacroValidation
  ARCHS=arm64 CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM= COMPILER_INDEX_STORE_ENABLE=NO)
minimum=()
[ -z "$(get .minimum)" ] || minimum=("IPHONEOS_DEPLOYMENT_TARGET=$(get .minimum)")

errors() { # <log>
  grep -E "(error|fatal error): " "$1" | grep -v "Kudos\[" | sort -u | head -80 | sed "s#$PWD/##g"
  grep -A8 -E "\.swift:[0-9]+:[0-9]+: error: " "$1" | grep -E ": note: " | sort -u | head -30 | sed "s#$PWD/##g"
}
warnings() { # <log>: the app's own warnings, counted by file and text
  grep -E "^/.*\.swift:[0-9]+:[0-9]+: warning: " "$1" | grep "$PWD/" | grep -v "$PACKAGES" | sort -u \
    | sed -E "s#$PWD/##; s#:[0-9]+:[0-9]+: warning: #: #" | sort | uniq -c > "$OUT/warnings.txt"
  echo "WARNINGS-START"; gzip -9 -c "$OUT/warnings.txt" | base64 -b 4000; echo "WARNINGS-END"
}

build_tests() { # <log> <derived data> [extra settings]
  local log="$1" derived="$2"; shift 2
  xcodebuild build-for-testing -destination 'generic/platform=iOS Simulator' -derivedDataPath "$derived" \
    "${common[@]}" "$@" > "$log" 2>&1
}

failures() { # <xcresult> <json out>: names and reasons
  xcrun xcresulttool get test-results summary --path "$1" --format json > "$2" || return 1
  jq -c '{result, totalTestCount, passedTests, failedTests, skippedTests, expectedFailures}' "$2"
  jq -r '.testFailures[]? | "FAILED \(.testIdentifierString): \(.failureText)"' "$2" | cut -c1-900 | head -150
}

watch_log() { # <log> <pid of xcodebuild>: a test that says nothing for a while is hung. Says which, where, and ends it.
  local log="$1" pid="$2" quiet last=0 same=0 size app
  quiet="$(get .quiet)"; quiet="${quiet:-6}"
  while kill -0 "$pid" 2> /dev/null; do
    sleep 20
    size="$(stat -f %z "$log" 2> /dev/null || echo 0)"
    if [ "$size" != "$last" ]; then last="$size"; same=0; continue; fi
    same=$((same + 20))
    [ "$same" -ge $((quiet * 60)) ] || continue
    same=0
    app="$(pgrep -x Kudos | head -1)"
    [ -n "$app" ] || continue
    step "nothing said for $quiet minutes; started and not finished:"
    comm -23 <(grep -oE "◇ Test .* started" "$log" | sed -E 's/^◇ Test //; s/ started$//; s/ with [0-9]+ .*//' | sort -u) \
      <(grep -oE "[✔✘] Test .* (passed|failed) after" "$log" | sed -E 's/^. Test //; s/ (passed|failed) after$//; s/ with [0-9]+ .*//' | sort -u) | head -12
    tail -5 "$log" | cut -c1-300
    ps -o %cpu=,rss=,etime= -p "$app"
    sample "$app" 3 -mayDie -file "$OUT/sample.txt" > /dev/null 2>&1
    grep -A150 -m1 "main-thread" "$OUT/sample.txt" | cut -c1-240
    step "ending the app; the tests after it go on"
    kill -9 "$app"
  done
}

run_tests() { # <udid> <label> [-only-testing…]: runs, prints, then tries only the failed ones once more
  local udid="$1" label="$2"; shift 2
  local bundle="$OUT/$label.xcresult" log="$OUT/$label.log" json="$OUT/$label.json" status=0
  step "testing $label"
  xcodebuild test-without-building -destination "$DEST" -derivedDataPath "$DERIVED" "${common[@]}" \
    "${minimum[@]+"${minimum[@]}"}" \
    -parallel-testing-enabled NO -test-timeouts-enabled YES -maximum-test-execution-time-allowance 900 \
    -resultBundlePath "$bundle" "$@" > "$log" 2>&1 &
  local build=$!
  watch_log "$log" "$build"
  wait "$build" || status=$?
  failures "$bundle" "$json" || { echo "no result bundle ($status)"; tail -40 "$log"; return 1; }
  grep -E "Test run with|Restarting after|crashed|Fatal error" "$log" | cut -c1-300 | sort -u | head -20
  # The arguments of a failing case and the test's own comment are only in the log.
  grep -E "recorded an issue|^ *↳" "$log" | cut -c1-700 | awk '!seen[$0]++' | head -60
  xcrun xcresulttool get test-results tests --path "$bundle" --format json > "$OUT/$label-tests.json"
  jq -r '.. | objects | select(.nodeType? == "Test Case" and .result? == "Skipped") | "SKIPPED " + (.nodeIdentifier // .name)' \
    "$OUT/$label-tests.json" | sort -u | head -40
  local again=()
  while IFS= read -r t; do [ -n "$t" ] && again+=("-only-testing:KudosTests/$t"); done \
    < <(jq -r '.testFailures[]?.testIdentifierString' "$json" | sort -u | head -60)
  if [ ${#again[@]} -gt 0 ] && [ "${AGAIN:-1}" = 1 ]; then
    step "only the failed ones, again"
    xcodebuild test-without-building -destination "$DEST" -derivedDataPath "$DERIVED" "${common[@]}" \
      "${minimum[@]+"${minimum[@]}"}" \
      -parallel-testing-enabled NO "${again[@]}" -resultBundlePath "$OUT/$label-again.xcresult" \
      > "$OUT/$label-again.log" 2>&1 &
    build=$!
    watch_log "$OUT/$label-again.log" "$build"
    wait "$build" || true
    failures "$OUT/$label-again.xcresult" "$OUT/$label-again.json" | sed 's/^FAILED/FAILED AGAIN/'
    grep -E "recorded an issue|^ *↳" "$OUT/$label-again.log" | cut -c1-700 | awk '!seen[$0]++' | head -40
  fi
  [ "$(jq -r .failedTests "$json")" = 0 ] && [ "$(jq -r .totalTestCount "$json")" -gt 0 ]
}

new_simulator() { # <model>, leaves $udid
  local runtime
  runtime="$(xcrun simctl list runtimes -j | jq -r '[.runtimes[] | select(.isAvailable and (.name | startswith("iOS")))]
    | max_by([(.version | split(".") | map(tonumber)), -(.identifier | length)]) | .identifier')"
  udid="$(xcrun simctl create "Kudos $1" "$1" "$runtime" 2> /dev/null)" || {
    # A model with a runtime of its own (iPhone Duo).
    runtime="its own runtime"
    udid="$(xcrun simctl list devices available -j | jq -r --arg m "$1" \
      '[.devices | to_entries[] | .value[] | select(.name == $m)] | last | .udid')"
  }
  echo "$1 on $runtime: $udid"
  xcrun simctl bootstatus "$udid" -b > /dev/null
}

only=()
while IFS= read -r suite; do [ -n "$suite" ] && only+=("-only-testing:KudosTests/$suite"); done \
  < <(jq -r '.suites[]?' <<< "$TARGET")

emit() { # <file>: a small file, into the log
  echo "FILE-START $(basename "$1") $(wc -c < "$1" | tr -d ' ')"; base64 -b 4000 -i "$1"; echo "FILE-END"
}

touch_tests() { # <device>: real touches, with pictures and a recording
  local device="$1" label pictures="$OUT/pictures" bundle status=0 recorder
  label="$(tr -c 'A-Za-z0-9\n' - <<< "$device")"
  bundle="$OUT/touch-$label.xcresult"
  mkdir -p "$pictures"
  new_simulator "$device"
  local ui=(-project AO3_App_OpenSource.xcodeproj -scheme KudosUITests -clonedSourcePackagesDirPath "$PACKAGES"
    -skipPackagePluginValidation -skipMacroValidation ARCHS=arm64 CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM=
    COMPILER_INDEX_STORE_ENABLE=NO -derivedDataPath "$DERIVED")
  step "building the touch tests"
  if ! xcodebuild build-for-testing -destination "id=$udid" "${ui[@]}" > "$OUT/touch-build.log" 2>&1; then
    errors "$OUT/touch-build.log"; tail -3 "$OUT/touch-build.log"; return 1
  fi
  local plist; plist="$(ls -d "$DERIVED"/Build/Products/*-iphonesimulator/Kudos.app/Info.plist | head -1)"
  echo "120 pictures a second: $(plutil -extract CADisableMinimumFrameDurationOnPhone raw "$plist" 2>&1), minimum iOS $(plutil -extract MinimumOSVersion raw "$plist")"
  step "touching $device"
  local only=()
  while IFS= read -r t; do [ -n "$t" ] && only+=("-only-testing:KudosUITests/HomeDrawerTouchTests/$t"); done \
    < <(jq -r '.touches[]?' <<< "$TARGET")
  xcodebuild test-without-building -destination "id=$udid" "${ui[@]}" "${only[@]+"${only[@]}"}" \
    -skip-testing:KudosUITests/HomeDrawerTouchTests/testForTheRecording \
    -parallel-testing-enabled NO -test-timeouts-enabled YES -maximum-test-execution-time-allowance 600 \
    -resultBundlePath "$bundle" > "$OUT/touch.log" 2>&1 || status=1
  failures "$bundle" "$OUT/touch.json" || tail -40 "$OUT/touch.log"
  grep -E "^NOTE |error: -\[|Test Case.*(passed|failed)" "$OUT/touch.log" | cut -c1-600 | head -120
  sed -n '/TREE-START/,/TREE-END/p' "$OUT/touch.log" | cut -c1-260 | head -500
  step "what SwiftUI said about pages"
  xcrun simctl spawn "$udid" log show --last 15m --style compact \
    --predicate 'process == "Kudos" AND (eventMessage CONTAINS "avigationDestination" OR eventMessage CONTAINS "NavigationLink")' 2> /dev/null \
    | cut -c1-500 | awk '{k=$0; sub(/^[0-9-]+ [0-9:.]+ /,"",k)} !s[k]++' | head -20
  if [ "$(get .debug)" = true ]; then
    step "what the app said"
    xcrun simctl spawn "$udid" log show --last 40m --style compact --predicate 'eventMessage CONTAINS "DRAWER"' 2> /dev/null \
      | sed -E 's/^[0-9-]+ //; s/ (Df|Db|E|I) .*(DRAWER)/ \2/' | awk '{k=$0; sub(/^[0-9:.]+ /,"",k)} k!=last {print} {last=k}' | tail -600 | cut -c1-240
  fi
  if [ "$(get .record)" = true ]; then
    step "recording"
    xcrun simctl io "$udid" recordVideo --codec h264 --force "$OUT/recording.mp4" > /dev/null 2>&1 & recorder=$!
    sleep 3
    xcodebuild test-without-building -destination "id=$udid" "${ui[@]}" \
      -only-testing:KudosUITests/HomeDrawerTouchTests/testForTheRecording -parallel-testing-enabled NO \
      -resultBundlePath "$OUT/recording.xcresult" > "$OUT/recording.log" 2>&1 || status=1
    kill -INT "$recorder"; wait "$recorder" || true
    grep -E "^NOTE |error: -\[|Test Case.*(passed|failed)" "$OUT/recording.log" | cut -c1-600
    avconvert --preset Preset960x540 --source "$OUT/recording.mp4" --output "$pictures/recording-$label.mp4" --replace \
      > /dev/null 2>&1 || cp "$OUT/recording.mp4" "$pictures/recording-$label.mp4"
    ls -l "$OUT/recording.mp4" "$pictures"
  fi
  step "pictures"
  mkdir -p "$OUT/raw"
  xcrun xcresulttool export attachments --path "$bundle" --output-path "$OUT/raw" > /dev/null 2>&1 || echo "no attachments"
  jq -r '.[].attachments[]? | [.exportedFileName, .suggestedHumanReadableName] | @tsv' "$OUT/raw/manifest.json" 2> /dev/null \
    | while IFS=$'\t' read -r file name; do
      case "$name" in shot-*)
        short="$(sed -E 's/_[0-9]+_[0-9A-F-]{36}//; s/\.(png|heic|jpg|jpeg)$//' <<< "$name")"
        sips -Z 1000 -s format jpeg -s formatOptions 55 "$OUT/raw/$file" --out "$pictures/$label-$short.jpg" > /dev/null ;;
      esac
    done
  for file in "$pictures"/*; do [ -f "$file" ] && emit "$file"; done
  xcrun simctl shutdown "$udid" || true
  return "$status"
}

case "$KIND" in
touch)
  git apply "$TOOL/touch/uitests-target.patch" || exit 1
  [ "$(get .debug)" != true ] || git apply "$TOOL/touch/debug.patch" || exit 1
  mkdir -p KudosUITests && cp "$TOOL"/touch/*.swift KudosUITests/
  bad=0
  while IFS= read -r device <&3; do touch_tests "$device" || bad=1; done \
    3< <(jq -r '(.devices // ["iPhone 17"])[]' <<< "$TARGET")
  step "done"
  exit "$bad" ;;
mac)
  step "building the Mac app"
  status=0
  xcodebuild build -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DERIVED" "${common[@]}" \
    > "$OUT/mac.log" 2>&1 || status=$?
  errors "$OUT/mac.log"; tail -3 "$OUT/mac.log"
  [ "$status" != 0 ] || warnings "$OUT/mac.log"
  step "done"
  exit "$status" ;;
mactest)
  step "building the Mac app and its tests"
  if ! xcodebuild build-for-testing -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DERIVED" \
    "${common[@]}" > "$OUT/mac.log" 2>&1; then
    errors "$OUT/mac.log"; tail -3 "$OUT/mac.log"; exit 1
  fi
  tail -2 "$OUT/mac.log"
  warnings "$OUT/mac.log"
  DEST='platform=macOS,arch=arm64' status=0
  run_tests mac mac "${only[@]+"${only[@]}"}" || status=1
  step "done"
  exit "$status" ;;
ios|mutate)
  [ "$(get .debug)" != true ] || git apply "$TOOL/touch/debug-ios.patch" || exit 1
  if [ -n "$(get .minimum)" ]; then
    step "building with the branch's own minimum"
    if ! build_tests "$OUT/own.log" "$RUNNER_TEMP/derived-own"; then
      errors "$OUT/own.log"; tail -3 "$OUT/own.log"; exit 1
    fi
    grep -E "IPHONEOS_DEPLOYMENT_TARGET|deployment target" "$OUT/own.log" | sort -u | head
    tail -2 "$OUT/own.log"
  fi
  step "building"
  if ! build_tests "$OUT/build.log" "$DERIVED" "${minimum[@]+"${minimum[@]}"}"; then
    errors "$OUT/build.log"; tail -3 "$OUT/build.log"; exit 1
  fi
  tail -2 "$OUT/build.log"
  warnings "$OUT/build.log"
  if [ -n "$(get .runtime)" ]; then
    step "downloading the iOS $(get .runtime) simulator"
    xcodebuild -downloadPlatform iOS -buildVersion "$(get .runtime)" 2>&1 | tr '\r' '\n' | tail -4
    xcrun simctl list runtimes | grep iOS
  fi
  bad=0
  while IFS= read -r device <&3; do
    new_simulator "$device"
    DEST="id=$udid"
    label="$(tr -c 'A-Za-z0-9\n' - <<< "$device")"
    if [ "$KIND" = ios ]; then
      run_tests "$udid" "$label" "${only[@]+"${only[@]}"}" || bad=1
      if [ "$(get .debug)" = true ]; then
        for log in "$OUT/$label.log" "$OUT/$label-again.log"; do
          [ -f "$log" ] || continue
          step "what $(basename "$log") says about building"
          grep -E "PLACE|DashboardRegionHost|DuoFoldAdaptiveScrollHost|Test .*(started|passed|failed)" "$log" \
            | cut -c1-420 | uniq -c | tail -320
        done
      fi
    else
      # Each patch breaks one thing on purpose. A patch whose suites still pass names a test that proves nothing.
      for patch in "$TOOL/mutations/$(get .patches)"/*.patch; do
        name="$(basename "$patch" .patch)"
        pick=()
        while IFS= read -r suite; do pick+=("-only-testing:KudosTests/$suite"); done \
          < <(sed -n 's/^suites: //p' "$patch" | tr ' ' '\n')
        step "breaking: $name"
        git apply "$patch" || { echo "MUTANT $name: DOES NOT APPLY"; bad=1; continue; }
        if build_tests "$OUT/$name.log" "$DERIVED" "${minimum[@]+"${minimum[@]}"}"; then
          if AGAIN=0 run_tests "$udid" "m-$name" "${pick[@]}"; then
            echo "MUTANT $name: SURVIVED"; bad=1
          else
            echo "MUTANT $name: caught"
          fi
        else
          errors "$OUT/$name.log" | head -10; echo "MUTANT $name: DOES NOT COMPILE"; bad=1
        fi
        git apply -R "$patch"
      done
    fi
    xcrun simctl shutdown "$udid" || true
  done 3< <(jq -r '(.devices // ["iPhone 17"])[]' <<< "$TARGET")
  step "done"
  exit "$bad" ;;
*) echo "no such kind: $KIND"; exit 64 ;;
esac
