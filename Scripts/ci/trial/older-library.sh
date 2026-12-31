#!/bin/bash
# A trial on a throwaway branch: the tests on a real older library, as they are and with one mistake at a time planted
# in the code that opens it. Each mistake has to turn the right tests red. Never merge this.
set -uo pipefail
cd "$(dirname "$0")/../../.." || exit 1
# shellcheck source=Scripts/ci/simulator.sh
. Scripts/ci/simulator.sh
DERIVED="$RUNNER_TEMP/derived"
OUT="$RUNNER_TEMP/trial"
OPENER=kudos-ao3-reader/App/LibraryStoreOpener.swift
SUITE=KudosTests/PersistenceGateSuites/UpgradeFromOlderLibraryTests
mkdir -p "$OUT"
wrong=0
say() { echo "$(date -u +%T) $*"; }

for_this_simulator
build() {
  xcodebuild build-for-testing -project AO3_App_OpenSource.xcodeproj -scheme AO3_App_OpenSource \
    -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DERIVED" \
    -clonedSourcePackagesDirPath "$RUNNER_TEMP/packages" -onlyUsePackageVersionsFromResolvedFile \
    -skipPackagePluginValidation -skipMacroValidation ARCHS=arm64 CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM= \
    COMPILER_INDEX_STORE_ENABLE=NO ${target[@]+"${target[@]}"} > "$OUT/build-$1.log" 2>&1 && return 0
  grep -E "(error|fatal error): " "$OUT/build-$1.log" | sort -u | head -60
  grep -A14 -E "^macro expansion .*error: " "$OUT/build-$1.log" | cut -c1-240 | head -60
  tail -15 "$OUT/build-$1.log"
  return 1
}

# run <name> <suite>...: prints every test that failed, with its words, and leaves "ran" and "failed" in $OUT/<name>.txt
run() {
  local name="$1" select=()
  shift
  for suite in "$@"; do select+=("-only-testing:$suite"); done
  new_simulator "Kudos trial $name" > /dev/null
  xcodebuild test-without-building -xctestrun "$(ls "$DERIVED"/Build/Products/AO3_App_OpenSource_*.xctestrun)" \
    -destination "id=$udid" "${select[@]}" -parallel-testing-enabled NO -resultBundlePath "$OUT/$name.xcresult" \
    > "$OUT/test-$name.log" 2>&1
  xcrun xcresulttool get test-results tests --path "$OUT/$name.xcresult" --format json > "$OUT/$name.json" \
    || tail -30 "$OUT/test-$name.log"
  python3 - "$OUT/$name.json" "$OUT/$name.txt" <<'PY'
import json, sys
ran, failed = [], []
def words(node):
    if node.get("nodeType") == "Failure Message": yield node["name"]
    for child in node.get("children", []): yield from words(child)
def walk(node):
    if node.get("nodeType") == "Test Case":
        ran.append(node["name"])
        if node.get("result") != "Passed":
            failed.append(node["name"].split("(")[0])
            print("   ", node.get("result"), node["name"])
            for line in list(words(node))[:4]: print("       ", line[:300])
        return
    for child in node.get("children", []): walk(child)
for node in json.load(open(sys.argv[1])).get("testNodes", []): walk(node)
print(f"    {len(ran)} ran, {len(failed)} didn't pass")
open(sys.argv[2], "w").write(f"{len(ran)} {' '.join(sorted(failed))}".strip() + "\n")
PY
  xcrun simctl delete "$udid"
}

# expect <name> <what the file must say>
expect() {
  if [ "$(cat "$OUT/$1.txt")" = "$2" ]; then echo "    as expected"; else
    echo "::error::$1: expected \"$2\", got \"$(cat "$OUT/$1.txt")\""; wrong=1; fi
}

app="$DERIVED/Build/Products/Debug-iphonesimulator/Kudos.app"
start() { Scripts/ci/upgrade/launch-on-older-library.sh "$app" > "$OUT/start-$1.log" 2>&1; local ended=$?; head -c 1500 "$OUT/start-$1.log"; return $ended; }

# plant <name> <line to change> <what it becomes>
plant() {
  git checkout -q -- "$OPENER"
  python3 - "$OPENER" "$2" "$3" <<'PY' || exit 1
import pathlib, sys
path, old, new = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
text = path.read_text()
assert text.count(old) == 1, (text.count(old), old)
path.write_text(text.replace(old, new))
PY
  say "planted: $1"
  build "$1" || { echo "::error::$1 doesn't build"; exit 1; }
}

say "building"
build healthy || exit 1
say "the tests as they are"
run healthy "$SUITE"
expect healthy "6"
say "the app's own start on the older library"
start healthy || { echo "::error::the healthy app fails the start on the older library"; wrong=1; }
say "the opener's own tests"
run opener KudosTests/LibraryStoreOpenerTests

plant links-share-an-id "BookmarkIdentity.separateSharedIDs(in: container)" "// planted"
run links-share-an-id "$SUITE"
expect links-share-an-id "6 savedLinksDontShareAnIdentity"

plant searches-not-put-back "try MainSavedSearchRescue.putBack(into: container, storeURL: configuration.url, step: step)" "// planted"
run searches-not-put-back "$SUITE"
expect searches-not-put-back "6 savedSearchesKeepTheirFilters theLibraryIsStillThereAtTheNextLaunch"

plant no-copy-kept "try MainSavedSearchRescue.keepRollbackCopy(of: configuration.url, freeBytes: freeBytes)" "// planted"
run no-copy-kept "$SUITE"
expect no-copy-kept "6 savedSearchesKeepTheirFilters"
start no-copy-kept && { echo "::error::the start doesn't miss the copy"; wrong=1; }

plant stops-when-closed 'Log.library.error("Library store could not be checked or opened. Leaving it unchanged.")' 'fatalError("planted")'
start stops-when-closed && { echo "::error::the start doesn't see that the app stops"; wrong=1; }

git checkout -q -- "$OPENER"
say "finished, $([ $wrong = 0 ] && echo "all as expected" || echo "NOT all as expected")"
exit $wrong
