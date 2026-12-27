#!/bin/bash
# Sourced by run-tests.sh and run-integration.sh, so both test on the same kind of simulator.

# new_simulator <name>: makes and boots one that no earlier run touched, and leaves its id in $udid.
new_simulator() {
  local device runtime
  device="${KUDOS_CI_DEVICE:-iPhone 17}"
  runtime="$(xcrun simctl list runtimes -j | jq -r '[.runtimes[] | select(.isAvailable and (.name | startswith("iOS")))]
    | max_by([(.version | split(".") | map(tonumber)), -(.identifier | length)]) | .identifier')"
  udid="$(xcrun simctl create "$1" "$device" "$runtime")"
  echo "$device on $runtime"
  xcrun simctl bootstatus "$udid" -b > /dev/null
}
