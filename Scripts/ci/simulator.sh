#!/bin/bash
# Sourced by the scripts that build for a simulator or run one, so they all mean the same kind.

# newest_ios <field>: the version or the identifier of the newest iOS that has a simulator here and that this Xcode
# knows. GitHub also installs the simulators of an Xcode that isn't released yet.
newest_ios() {
  local sdk
  sdk="$(xcrun --sdk iphonesimulator --show-sdk-version)"
  xcrun simctl list runtimes -j | jq -r --arg field "$1" --arg sdk "$sdk" \
    '[.runtimes[] | select(.isAvailable and (.name | startswith("iOS")))
        | select((.version | split(".") | map(tonumber)) <= ($sdk | split(".") | map(tonumber)) + [99])]
      | max_by([(.version | split(".") | map(tonumber)), -(.identifier | length)]) | .[$field]'
}

# for_this_simulator: leaves in $target what xcodebuild has to be told when the app asks for a newer iOS than this Mac
# has a simulator for. Then the build for the simulator, and only that one, asks for less.
for_this_simulator() {
  local wanted newest
  target=()
  wanted="$(sed -nE 's/.*IPHONEOS_DEPLOYMENT_TARGET = ([0-9.]+);.*/\1/p' AO3_App_OpenSource.xcodeproj/project.pbxproj \
    | sort -V | tail -1)"
  newest="$(newest_ios version)"
  if [ "$(printf '%s\n%s\n' "$wanted" "$newest" | sort -V | tail -1)" != "$newest" ]; then
    echo "::notice::The app asks for iOS $wanted and the newest simulator here has $newest, so this is built for that."
    # shellcheck disable=SC2034 # the script that sources this one uses it
    target=("IPHONEOS_DEPLOYMENT_TARGET=$newest")
  fi
}

# new_simulator <name>: makes and boots one that no earlier run touched, and leaves its id in $udid.
new_simulator() {
  local device runtime
  device="${KUDOS_CI_DEVICE:-iPhone 17}"
  runtime="$(newest_ios identifier)"
  udid="$(xcrun simctl create "$1" "$device" "$runtime")"
  echo "$device on $runtime"
  xcrun simctl bootstatus "$udid" -b > /dev/null
}
