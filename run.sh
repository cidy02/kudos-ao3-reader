#!/bin/bash
# One target of targets.json, from inside the checked-out app (src). Everything worth knowing goes to the log:
# artifacts can't be read from where the branches are worked on.
#
#   kind    ios (build, run the tests) | mac (build the Mac app) | mutate (build, then each patch of a set)
#           mactest (build the Mac app and its tests, run the suites: the whole set was never written for the Mac)
#           release (the iPhone app as released: its privacy manifests, and which covered calls each piece makes)
#   suites  optional: only these suites
#   devices optional: simulator models, default ["iPhone 17"]
#   minimum optional: an IPHONEOS_DEPLOYMENT_TARGET for the test build, for a branch whose minimum is newer
#           than the newest simulator. The branch's own minimum is compiled first.
#   runtime optional: an iOS runtime to download before testing
#   patches optional: folder under mutations/
#   times   optional, for ios: run the suites this often, and count each test's passes
#   fresh   optional, with times: the app starts anew for each
#   load    optional, with times: keep this many processor cores busy meanwhile
#   probe   optional: a patch under probes/ to apply first (a look at one case, never a result)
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

watch_log() { # <log>: says every five minutes how far the tests are, and ends a run in which no test ends for 15
  local log="$1" now quiet=0 minutes=0 done=-1
  while sleep 60; do
    minutes=$((minutes + 1))
    # A repeated test says only that its next turn started.
    now="$(grep -cE "Test .* (passed|failed) after|started \(repetition" "$log" || true)"
    [ "$now" -gt 3 ] || now="0, $(wc -c < "$log" | tr -d ' ') bytes" # such lines may be missing: then any output counts
    if [ "$now" = "$done" ]; then quiet=$((quiet + 1)); else quiet=0; done="$now"; fi
    [ $((minutes % 5)) -ne 0 ] || echo "after $minutes min: $now lines; $(grep -oE "repetition [0-9]+" "$log" | tail -1)," \
      "$(grep -c "recorded an issue" "$log") issues; $(grep -E "Test .* started" "$log" | tail -1 | cut -c1-140)"
    [ "$quiet" -ge 15 ] || continue
    echo "STOOD STILL: no test ended for 15 minutes. The last tests that started and didn't end:"
    grep -E "Test .* started" "$log" | sed 's/^.*Test /Test /; s/ started.*//' | sort -u > "$OUT/began"
    grep -E "Test .* (passed|failed) after" "$log" | sed -E 's/^.*Test /Test /; s/ (passed|failed) after.*//' \
      | sort -u > "$OUT/ended"
    comm -23 "$OUT/began" "$OUT/ended" | tail -15
    tail -40 "$log" | cut -c1-400
    local app; app="$(pgrep -f 'CoreSimulator/.*kudos-ao3-reader.app/kudos-ao3-reader' | head -1)"
    [ -z "$app" ] || { echo "WHERE IT STANDS"; sample "$app" 2 2> /dev/null | sed -n '/^Call graph/,/^Total number/p' \
      | cut -c1-220 | head -110; }
    pkill -INT xcodebuild; sleep 60; pkill -KILL xcodebuild
    return
  done
}
build_tests() { # <log> <derived data> [extra settings]
  local log="$1" derived="$2"; shift 2
  xcodebuild build-for-testing -destination 'generic/platform=iOS Simulator' -derivedDataPath "$derived" \
    "${common[@]}" "$@" > "$log" 2>&1
}

failures() { # <xcresult> <json out>: names and reasons
  xcrun xcresulttool get test-results summary --path "$1" --format json > "$2" || return 1
  jq -c '{result, totalTestCount, passedTests, failedTests, skippedTests, expectedFailures}' "$2"
  jq -r '.testFailures[]? | "FAILED \(.testIdentifierString): \(.failureText)"' "$2" | cut -c1-900 | head -160
}

run_tests() { # <udid> <label> [-only-testing…]: runs, prints, then tries only the failed ones once more
  local udid="$1" label="$2"; shift 2
  local bundle="$OUT/$label.xcresult" log="$OUT/$label.log" json="$OUT/$label.json" status=0
  step "testing $label"
  : > "$log"; watch_log "$log" & local watcher=$!
  xcodebuild test-without-building -destination "$DEST" -derivedDataPath "$DERIVED" "${common[@]}" \
    "${minimum[@]+"${minimum[@]}"}" \
    -parallel-testing-enabled NO -test-timeouts-enabled YES -maximum-test-execution-time-allowance 900 \
    -resultBundlePath "$bundle" "$@" >> "$log" 2>&1 || status=$?
  { kill "$watcher"; wait "$watcher"; } 2> /dev/null
  failures "$bundle" "$json" || { echo "no result bundle ($status)"; tail -40 "$log"; return 1; }
  grep -E "Test run with|Restarting after|crashed|Fatal error" "$log" | cut -c1-300 | sort -u | head -20
  # The arguments of a failing case and the test's own comment are only in the log.
  grep -E "recorded an issue|^ *↳" "$log" | cut -c1-700 | awk '!seen[$0]++' | head -60
  xcrun xcresulttool get test-results tests --path "$bundle" --format json > "$OUT/$label-tests.json"
  jq -r '.. | objects | select(.nodeType? == "Test Case" and .result? == "Skipped") | "SKIPPED " + (.nodeIdentifier // .name)' \
    "$OUT/$label-tests.json" | sort -u | head -40
  jq -r '.. | objects | select(.nodeType? == "Test Case" and (.durationInSeconds // 0) > 20)
    | "SLOW \(.durationInSeconds | round) s \(.nodeIdentifier // .name)"' "$OUT/$label-tests.json" | sort -t' ' -k2 -rn | head -25
  echo "TESTS-START"
  jq -r '.. | objects | select(.nodeType? == "Test Case") | (.result // "?") + " " + (.nodeIdentifier // .name)' \
    "$OUT/$label-tests.json" | sort -u | gzip -9 -c | base64 -b 4000
  echo "TESTS-END"
  local again=()
  while IFS= read -r t; do [ -n "$t" ] && again+=("-only-testing:KudosTests/$t"); done \
    < <(jq -r '.testFailures[]?.testIdentifierString' "$json" | sort -u | head -60)
  if [ ${#again[@]} -gt 0 ] && [ "${AGAIN:-1}" = 1 ]; then
    step "only the failed ones, again"
    xcodebuild test-without-building -destination "$DEST" -derivedDataPath "$DERIVED" "${common[@]}" \
      "${minimum[@]+"${minimum[@]}"}" \
      -parallel-testing-enabled NO "${again[@]}" -resultBundlePath "$OUT/$label-again.xcresult" \
      > "$OUT/$label-again.log" 2>&1
    failures "$OUT/$label-again.xcresult" "$OUT/$label-again.json" | sed 's/^FAILED/FAILED AGAIN/'
    grep -E "recorded an issue|^ *↳" "$OUT/$label-again.log" | cut -c1-700 | awk '!seen[$0]++' | head -40
  fi
  [ "$(jq -r .failedTests "$json")" = 0 ] && [ "$(jq -r .totalTestCount "$json")" -gt 0 ]
}

COVERED='_(mach_absolute_time|f?getattrlist(at|bulk)?|f?l?statx?(at)?(\$[A-Z0-9]+)?|f?statv?fs(\$[A-Z0-9]+)?|NSURL(Creation|ContentModification)DateKey|NSURLVolume(Available|Total)Capacity[A-Za-z]*Key|NSFile(Creation|Modification)Date|NSFileSystem(Free)?Size|OBJC_CLASS_\$_NSUserDefaults|sysctl(byname)?|clock_gettime(_nsec_np)?)$'
calls() { # <mach-o or archive>: the covered calls it makes, counted by object
  xcrun nm -u -arch arm64 "$1" 2> /dev/null | grep -oE "^ *(U )?$COVERED" | tr -d ' ' | sort | uniq -c | awk '{printf "%s x%s, ", $2, $1}'
}
manifests() { # <folder>
  find "$1" -name '*.xcprivacy' | sort | while IFS= read -r f; do
    echo "MANIFEST ${f#"$1"/}: $(plutil -lint "$f" | sed 's/.*: //') $(plutil -convert json -o - "$f")"
  done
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

many() { # <udid> <label> <times> -only-testing…: each test that often in a row, then its passes
  local label="$2" times="$3"; shift 3
  local bundle="$OUT/$label.xcresult" log="$OUT/$label.log" json="$OUT/$label.json"
  local fresh=() hogs=()
  [ "$(get .fresh)" != true ] || fresh=(-test-repetition-relaunch-enabled YES)
  local load i; load="$(get .load)"
  step "testing $label, $times times, $(sysctl -n hw.ncpu) cores, ${load:-0} kept busy once the first test has started"
  : > "$log"
  for ((i = 0; i < ${load:-0}; i++)); do
    { until grep -q "Test .* started" "$log"; do sleep 1; done; exec yes > /dev/null; } & hogs+=($!)
  done
  watch_log "$log" & local watcher=$!
  xcodebuild test-without-building -destination "$DEST" -derivedDataPath "$DERIVED" "${common[@]}" \
    "${minimum[@]+"${minimum[@]}"}" -parallel-testing-enabled NO -test-iterations "$times" \
    "${fresh[@]+"${fresh[@]}"}" -resultBundlePath "$bundle" "$@" >> "$log" 2>&1
  { kill "$watcher"; wait "$watcher"; } 2> /dev/null
  [ ${#hogs[@]} = 0 ] || { kill "${hogs[@]}"; wait "${hogs[@]}"; } 2> /dev/null
  failures "$bundle" "$json" || { tail -40 "$log"; return 1; }
  [ "$(jq -r .totalTestCount "$json")" -gt 0 ] || { echo "NO TEST RAN:"; grep -vE "Kudos\[" "$log" | tail -60 | cut -c1-400; }
  grep -E "recorded an issue|^ *↳" "$log" | cut -c1-900 | awk '!seen[$0]++' | head -120
  grep "^LOOK" "$log" | cut -c1-1800 | awk '!seen[$0]++' | head -160
  xcrun xcresulttool get test-results tests --path "$bundle" --format json > "$OUT/$label-tests.json"
  jq -r '.. | objects | select(.nodeType? == "Test Case")
    | ([.. | objects | select(.nodeType? == "Repetition")] | [length, (map(select(.result == "Passed")) | length)]) as [$all, $ok]
    | "TIMES \(.nodeIdentifier // .name): \(.result), \($ok) of \($all) passed, \(.duration // "?")"' \
    "$OUT/$label-tests.json" | sort -u
  jq -c '[limit(2; .. | objects | select(.nodeType? == "Repetition"))]' "$OUT/$label-tests.json" | cut -c1-600
  if [ "$(get .probe)" != "" ] && [ "$(jq -r .failedTests "$json")" != 0 ]; then
    step "what WebKit said"
    xcrun simctl spawn "${DEST#id=}" log show --last 60m --style compact \
      --predicate 'subsystem BEGINSWITH "com.apple.WebKit" AND (messageType == error OR messageType == fault OR category == "Process" OR category == "ProcessSuspension")' \
      2> /dev/null | cut -c1-260 | awk '{k=$0; sub(/^[^ ]+ [^ ]+ /, "", k); gsub(/0x[0-9a-f]+|[0-9]+/, "#", k); if (n[k]++ < 6) print}' | tail -150
  fi
  [ "$(jq -r .failedTests "$json")" = 0 ] && [ "$(jq -r .totalTestCount "$json")" -gt 0 ]
}

[ -z "$(get .probe)" ] || { git apply "$TOOL/probes/$(get .probe).patch" && echo "probe: $(get .probe)"; } || exit 1

case "$KIND" in
mac)
  step "building the Mac app"
  status=0
  xcodebuild build -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DERIVED" "${common[@]}" \
    > "$OUT/mac.log" 2>&1 || status=$?
  errors "$OUT/mac.log"; tail -3 "$OUT/mac.log"
  [ "$status" != 0 ] || warnings "$OUT/mac.log"
  manifests "$DERIVED/Build/Products"
  step "done"
  exit "$status" ;;
release)
  step "building the iPhone app as released"
  status=0
  xcodebuild build -configuration Release -destination 'generic/platform=iOS' -derivedDataPath "$DERIVED" \
    "${common[@]}" CODE_SIGN_ENTITLEMENTS= > "$OUT/release.log" 2>&1 || status=$?
  errors "$OUT/release.log"; tail -3 "$OUT/release.log"
  [ "$status" = 0 ] || exit "$status"
  products="$DERIVED/Build/Products/Release-iphoneos"
  app="$products/Kudos.app"
  step "privacy manifests"
  find "$app" -maxdepth 1 | sed "s#$app/##" | sort | tr '\n' ' '; echo
  ls "$app/PlugIns" "$app/Frameworks" 2> /dev/null
  manifests "$app"
  plutil -p "$app/PrivacyInfo.xcprivacy"; plutil -p "$app/PlugIns/KudosWidgets.appex/PrivacyInfo.xcprivacy"
  step "covered calls in what ships"
  find "$app" -type f -perm +111 | while IFS= read -r f; do
    file -b "$f" | grep -q Mach-O || continue
    echo "SHIPS ${f#"$app"/}: $(calls "$f")"
    echo "  selectors: $(otool -v -s __TEXT __objc_methname "$f" 2> /dev/null \
      | grep -oE '[A-Za-z]*(systemUptime|[mM]odificationDate|creationDate|activeInputModes)[A-Za-z:]*$' | sort -u | tr '\n' ' ')"
  done
  step "covered calls in each linked piece"
  find "$products" -maxdepth 1 \( -name '*.o' -o -name '*.a' \) | sort | while IFS= read -r f; do
    echo "PIECE $(basename "$f"): $(calls "$f")"
  done
  find Vendor build "$PACKAGES/artifacts" -path '*ios-arm64*' ! -path '*simulator*' -type f \
    \( -name '*.a' -o ! -name '*.*' \) 2> /dev/null | sort | while IFS= read -r f; do
    file -b "$f" | grep -qE 'Mach-O|ar archive' || continue
    echo "BINARY $f: $(calls "$f")"
    xcrun nm -A -u -arch arm64 "$f" 2> /dev/null | grep -E 'mach_absolute_time|getattrlist' | cut -c1-240 | head -8
  done
  step "done" ;;
mactest)
  step "building the Mac app and its tests"
  if ! xcodebuild build-for-testing -destination 'platform=macOS,arch=arm64' -derivedDataPath "$DERIVED" \
    "${common[@]}" > "$OUT/mac.log" 2>&1; then
    errors "$OUT/mac.log"; tail -3 "$OUT/mac.log"; exit 1
  fi
  tail -2 "$OUT/mac.log"
  warnings "$OUT/mac.log"
  manifests "$DERIVED/Build/Products"
  DEST='platform=macOS,arch=arm64' status=0
  run_tests mac mac "${only[@]+"${only[@]}"}" || status=1
  step "done"
  exit "$status" ;;
ios|mutate)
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
    if [ "$KIND" = ios ] && [ -n "$(get .times)" ]; then
      many "$udid" "$label" "$(get .times)" "${only[@]}" || bad=1
    elif [ "$KIND" = ios ]; then
      run_tests "$udid" "$label" "${only[@]+"${only[@]}"}" || bad=1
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
