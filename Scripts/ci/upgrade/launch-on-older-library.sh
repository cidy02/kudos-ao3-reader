#!/bin/bash
# Starts the finished app on the library of an older version, the way an update from the App Store does, and checks
# that it stays open, brings the store up to date and still has every work.
#
#   Scripts/ci/upgrade/launch-on-older-library.sh <products.tar.zst> [library name]
#
# UpgradeFromOlderLibraryTests looks at every value, through a container it makes itself. This looks at the one thing
# a test inside the app can't: the app's own start (`MyApp.sharedModelContainer`), which stops the app when the store
# won't open. Needs Scripts/ci/block-ao3.sh first: an app that starts looks its works up.
set -euo pipefail

PRODUCTS="$1"
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
WORK="${RUNNER_TEMP:-/tmp}/kudos-update"
FIXTURES="$ROOT/KudosTests/Fixtures/Upgrade"
BUNDLE=com.cidy02.Kudos
rm -rf "$WORK"
mkdir -p "$WORK/app"
zstd -q -d -c "$PRODUCTS" | tar -C "$WORK/app" -xf -
app="$(ls -d "$WORK"/app/Products/Debug-iphonesimulator/Kudos.app)"

if [ $# -gt 1 ]; then libraries=("$2"); else
  libraries=()
  for zip in "$FIXTURES"/*.zip; do libraries+=("$(basename "$zip" .zip)"); done
fi
runtime="$(xcrun simctl list runtimes -j | jq -r '[.runtimes[] | select(.isAvailable and (.name | startswith("iOS")))]
  | max_by([(.version | split(".") | map(tonumber)), -(.identifier | length)]) | .identifier')"

count() { sqlite3 -readonly "$store" "SELECT count(*) FROM ZSAVEDWORK $1;" 2> /dev/null || echo "?"; }

for library in "${libraries[@]}"; do
  works="$(jq '.works | length' "$FIXTURES/$library.json")"
  books="$(jq '[.works[] | select(.hasEPUB)] | length' "$FIXTURES/$library.json")"
  [ "$works" -gt 0 ] || { echo "::error::$library holds no works"; exit 1; }

  udid="$(xcrun simctl create "Kudos update $library" "iPhone 17" "$runtime")"
  xcrun simctl bootstatus "$udid" -b > /dev/null
  xcrun simctl install "$udid" "$app"
  data="$(xcrun simctl get_app_container "$udid" "$BUNDLE" data)"
  support="$data/Library/Application Support"
  store="$support/default.store"
  mkdir -p "$support" "$data/Library/Preferences"
  unzip -q -o "$FIXTURES/$library.zip" -d "$support"
  mv "$support/defaults.plist" "$data/Library/Preferences/$BUNDLE.plist"

  pid="$(xcrun simctl launch "$udid" "$BUNDLE" | awk '{print $NF}')"
  alive() { kill -0 "$pid" 2> /dev/null; }
  # The launch work ends with a cover for every work, in a column that the older store doesn't have.
  ready=no
  for _ in $(seq 60); do
    alive || break
    if [ "$(count 'WHERE ZCOVERRECIPEJSON IS NOT NULL')" = "$works" ]; then ready=yes; break; fi
    sleep 1
  done
  [ "$ready" = no ] || sleep 5
  if ! alive || [ "$ready" = no ] || [ "$(count '')" != "$works" ] || [ "$(count 'WHERE ZHASEPUB = 1')" != "$books" ]
  then
    alive && state=open || state=closed
    echo "::error::After an update from $library the app is $state, with $(count '') of $works works," \
      "$(count 'WHERE ZHASEPUB = 1') of $books books, $(count 'WHERE ZCOVERRECIPEJSON IS NOT NULL') brought up to date"
    xcrun simctl spawn "$udid" log show --last 3m --style compact \
      --predicate 'process == "Kudos" AND (messageType == error OR messageType == fault)' | tail -40 || true
    find "$HOME/Library/Logs/DiagnosticReports" -name 'Kudos*.ips' -mmin -5 -exec head -c 6000 {} \; || true
    exit 1
  fi
  echo "An update from $library opens with all $works works and $books books"
  xcrun simctl terminate "$udid" "$BUNDLE" || true
  xcrun simctl delete "$udid"
done
