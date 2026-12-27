#!/bin/bash
# Sourced by build-tests.sh, run-tests.sh and run-integration.sh, so all three mean the same kind of simulator.

# newest_ios <field>: the version or the identifier of the newest iOS that has a simulator here.
newest_ios() {
  xcrun simctl list runtimes -j | jq -r --arg field "$1" \
    '[.runtimes[] | select(.isAvailable and (.name | startswith("iOS")))]
      | max_by([(.version | split(".") | map(tonumber)), -(.identifier | length)]) | .[$field]'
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
