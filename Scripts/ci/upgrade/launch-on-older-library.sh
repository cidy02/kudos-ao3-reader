#!/bin/bash
# Starts the finished app on the library of an older version, the way an update from the App Store does, and checks
# that it stays open, brings the store up to date and still has every work.
#
#   Scripts/ci/upgrade/launch-on-older-library.sh <products.tar.zst, or a Kudos.app> [library name]
#
# UpgradeFromOlderLibraryTests looks at every value, through a container it makes itself. This looks at the one thing
# a test inside the app can't: the app's own start (`MyApp.openLaunchStore`). Before that it starts the app with
# something in the way, so that the library can't be opened: the app must stay open then too, and the library as it
# was. Needs Scripts/ci/block-ao3.sh first: an app that starts looks its works up.
set -euo pipefail

PRODUCTS="$1"
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
WORK="${RUNNER_TEMP:-/tmp}/kudos-update"
FIXTURES="$ROOT/KudosTests/Fixtures/Upgrade"
BUNDLE=com.cidy02.Kudos
rm -rf "$WORK"
mkdir -p "$WORK/app"
if [ -d "$PRODUCTS" ]; then app="$PRODUCTS"; else
  zstd -q -d -c "$PRODUCTS" | tar -C "$WORK/app" -xf -
  app="$(ls -d "$WORK"/app/Products/Debug-iphonesimulator/Kudos.app)"
fi

if [ $# -gt 1 ]; then libraries=("$2"); else
  libraries=()
  for zip in "$FIXTURES"/*.zip; do libraries+=("$(basename "$zip" .zip)"); done
fi
# shellcheck source=Scripts/ci/simulator.sh
. "$ROOT/Scripts/ci/simulator.sh"
runtime="$(newest_ios identifier)"

count() { sqlite3 -readonly "$store" "SELECT count(*) FROM ZSAVEDWORK $1;" 2> /dev/null || echo "?"; }
searches() { sqlite3 -readonly "$store" "SELECT count(*) FROM ZSAVEDSEARCH;" 2> /dev/null || echo "?"; }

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
  # A reader's saved searches once kept the whole library from opening (MainSavedSearchRescue.swift).
  searched="$(searches)"
  [ "$searched" -gt 0 ] || { echo "::error::$library holds no saved searches"; exit 1; }
  # Counting left an empty journal beside the store. Without one it's harder to open, so the app gets it without.
  rm -f "$store-wal" "$store-shm"

  said="$WORK/$library.log"
  start() { pid="$(xcrun simctl launch --stdout="$said" --stderr="$said" "$udid" "$BUNDLE" | awk '{print $NF}')"; }
  alive() { kill -0 "$pid" 2> /dev/null; }

  # A folder where the opener keeps its lock: it can't take the lock, and without it it may not touch the library.
  inTheWay="$store.rescue.lock"
  mkdir -p "$inTheWay/in the way"
  start
  for _ in $(seq 25); do alive || break; sleep 1; done
  if ! alive || [ "$(searches)" != "$searched" ] || [ "$(count 'WHERE ZCOVERRECIPEJSON IS NOT NULL')" != "?" ]; then
    alive && state="is open" || state="stopped"
    echo "::error::With $library kept from opening the app $state, and the library has $(searches) of" \
      "$searched saved searches and $(count 'WHERE ZCOVERRECIPEJSON IS NOT NULL') covers (it should stay as it was)"
    tail -c 3000 "$said" || true
    exit 1
  fi
  echo "With $library kept from opening the app stays open, and the library as it was"
  xcrun simctl terminate "$udid" "$BUNDLE"
  rm -r "$inTheWay"
  # Again without a journal, after what is in it has gone to the store.
  sqlite3 "$store" "PRAGMA wal_checkpoint(TRUNCATE);" > /dev/null
  rm -f "$store-wal" "$store-shm"
  start
  # The launch work ends with a cover for every work, in a column that the older store doesn't have.
  ready=no
  for _ in $(seq 60); do
    alive || break
    if [ "$(count 'WHERE ZCOVERRECIPEJSON IS NOT NULL')" = "$works" ]; then ready=yes; break; fi
    sleep 1
  done
  [ "$ready" = no ] || sleep 5
  if ! alive || [ "$ready" = no ] || [ "$(count '')" != "$works" ] \
    || [ "$(count 'WHERE ZHASEPUB = 1')" != "$books" ] || [ "$(searches)" != "$searched" ] \
    || [ ! -s "$store.before-saved-searches/default.store" ]
  then
    alive && state=open || state=closed
    echo "::error::After an update from $library the app is $state, with $(count '') of $works works," \
      "$(count 'WHERE ZHASEPUB = 1') of $books books, $(searches) of $searched saved searches," \
      "$(count 'WHERE ZCOVERRECIPEJSON IS NOT NULL') brought up to date; the copy of the library as it was:" \
      "$(ls -l "$store.before-saved-searches/default.store" 2>&1)"
    # What the app said last, a fatal error's own words included, and where it stopped.
    tail -c 6000 "$said" || true
    find "$HOME/Library/Logs/DiagnosticReports" -name 'Kudos*.ips' -mmin -5 -print0 | while IFS= read -r -d '' report; do
      tail -n +2 "$report" | jq -r '.termination.indicator,
        (.threads[] | select(.triggered) | .frames[:12][] | "  \(.symbol // "?") \(.sourceFile // ""):\(.sourceLine // "")")' || true
    done
    exit 1
  fi
  echo "An update from $library opens with all $works works, $books books and $searched saved searches"
  xcrun simctl terminate "$udid" "$BUNDLE" || true
  xcrun simctl delete "$udid"
done
