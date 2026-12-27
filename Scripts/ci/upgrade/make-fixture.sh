#!/bin/bash
# Makes the older library that UpgradeFromOlderLibraryTests opens, with the older version's own code.
#
#   Scripts/ci/upgrade/make-fixture.sh <checkout of the older version> <output directory>
#
# Runs on a hosted Mac (Scripts/ci/block-ao3.sh first): the older version is built and run in a new simulator, and
# UpgradeFixtureMaker.swift fills its library. Leaves <name>.zip (the store, the books, the settings) and
# <name>.json (what that version says the library holds) in the output directory, and prints both between markers so
# they can be taken from the job's log (from-log.py). The result is committed under KudosTests/Fixtures/Upgrade; this
# runs again only to add another older version.
set -euo pipefail

OLD="$(cd "$1" && pwd)"
mkdir -p "$2"
OUT="$(cd "$2" && pwd)"
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${RUNNER_TEMP:-/tmp}/kudos-upgrade"
NAME="library-$(git -C "$OLD" log -1 --format=%cs-%h --abbrev=9)"
mkdir -p "$WORK"

[ "$(git -C "$OLD" rev-parse HEAD)" != "$(git -C "$HERE" rev-parse HEAD)" ] || {
  echo "::error::$OLD is today's version, not an older one"; exit 64; }

python3 "$HERE/books.py" "$WORK/books"

# Only the maker: the older version's own tests have nothing to do here, and would only cost build time.
find "$OLD/KudosTests" -name '*.swift' -delete
cp "$HERE/UpgradeFixtureMaker.swift" "$OLD/KudosTests/"

runtime="$(xcrun simctl list runtimes -j | jq -r '[.runtimes[] | select(.isAvailable and (.name | startswith("iOS")))]
  | max_by([(.version | split(".") | map(tonumber)), -(.identifier | length)]) | .identifier')"
udid="$(xcrun simctl create "Kudos upgrade" "iPhone 17" "$runtime")"
echo "iPhone 17 on $runtime"

status=0
TEST_RUNNER_UPGRADE_BOOKS="$WORK/books" TEST_RUNNER_UPGRADE_OUT="$WORK/out" \
  xcodebuild test -project "$OLD/AO3_App_OpenSource.xcodeproj" -scheme AO3_App_OpenSource \
  -destination "id=$udid" -derivedDataPath "$WORK/derived" -parallel-testing-enabled NO \
  -only-testing:KudosTests/UpgradeFixtureMaker -resultBundlePath "$WORK/made.xcresult" \
  -onlyUsePackageVersionsFromResolvedFile -skipPackagePluginValidation -skipMacroValidation \
  ARCHS=arm64 CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM= COMPILER_INDEX_STORE_ENABLE=NO \
  > "$WORK/xcodebuild.log" 2>&1 || status=$?
if [ "$status" -ne 0 ]; then
  grep -E "(error|fatal error): |Expectation failed|recorded an issue" "$WORK/xcodebuild.log" | sort -u | head -60 || true
  tail -40 "$WORK/xcodebuild.log"
  exit "$status"
fi

# Everything into the one file, as when the app closes. A damaged or empty store stops here.
store="$WORK/out/library/default.store"
sqlite3 "$store" 'PRAGMA wal_checkpoint(TRUNCATE);' > /dev/null
rm -f "$store-wal" "$store-shm"
[ "$(sqlite3 "$store" 'PRAGMA integrity_check;')" = ok ]
sqlite3 "$store" .schema > "$WORK/schema.sql"
echo "works: $(sqlite3 "$store" 'SELECT count(*) FROM ZSAVEDWORK;'), columns: $(sqlite3 "$store" \
  "SELECT count(*) FROM pragma_table_info('ZSAVEDWORK');")"
echo "a saved search's columns: $(sqlite3 "$store" \
  "SELECT group_concat(name, ' ') FROM pragma_table_info('ZSAVEDSEARCH');")"

python3 "$HERE/pack.py" "$WORK/out" "$OUT/$NAME"
echo "UPGRADE-FIXTURE-START $NAME"
tar -C "$OUT" -czf - "$NAME.zip" "$NAME.json" | base64 | tr -d '\n' | fold -w 160
echo
echo "UPGRADE-FIXTURE-END"
