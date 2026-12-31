#!/bin/bash
# Builds the app that is handed out, from a commit that passed everything, and writes down what it is.
#
#   Scripts/ci/deliver.sh <output directory>
#
# Leaves the unsigned .ipa, its symbol files, build.json (version, build number, commit, branch, checksum, the runs that
# tested and built it) and SHA256SUMS there. KUDOS_TESTED_BY is the run that tested it, when that was an earlier one.
# Refuses a changed working tree, so the commit in build.json is all that went in.
set -euo pipefail

mkdir -p "$1"
OUT="$(cd "$1" && pwd)"
cd "$(dirname "$0")/../.."
commit="$(git rev-parse HEAD)"
# One line of numbers for GitHub and the owner's Mac: Scripts/ci/build_number.py says how.
build="$(python3 Scripts/ci/build_number.py)" || { echo "::error::the build number needs the whole history"; exit 1; }
# The project takes in every file in these folders, so one that git doesn't know would be built in as well.
as_committed() {
  git diff --exit-code HEAD > /dev/null \
    && [ -z "$(git status --porcelain --untracked-files=all -- Config KudosShared KudosWidgets kudos-ao3-reader)" ]
}
as_committed || { echo "::error::files differ from commit $commit"; exit 1; }

Scripts/build-unsigned-ipa.sh "$OUT" > "$OUT/build.log" 2>&1 || {
  grep -E "(error|fatal error): " "$OUT/build.log" | sort -u | head -40 | sed 's/^/::error::/' || true
  tail -25 "$OUT/build.log"
  exit 1
}
as_committed || { echo "::error::the build changed the app's own files"; exit 1; }

version="$(python3 Scripts/ci/check_ipa.py "$OUT"/Kudos-*.ipa --commit "$commit" --build "$build" \
  --project AO3_App_OpenSource.xcodeproj/project.pbxproj)"
ipa="Kudos-$version-$build-${commit:0:9}.ipa"
mv "$OUT"/Kudos-*.ipa "$OUT/$ipa"
( cd "$OUT" && shasum -a 256 "$ipa" > SHA256SUMS )
# Without these files nobody can read where in the code this build crashed, and they can't be made again later.
products="$PWD/.build/ipa-derived/Build/Products/Release-iphoneos"
[ -d "$products/Kudos.app.dSYM" ] || { echo "::error::the build left no symbol files in $products"; ls "$products"; exit 1; }
( cd "$products" && zip -qry "$OUT/${ipa%.ipa}.dSYM.zip" ./*.dSYM )
jq -n --arg version "$version" --arg build "$build" --arg commit "$commit" --arg branch "${GITHUB_REF_NAME:-}" \
  --arg file "$ipa" --arg sha256 "$(cut -d' ' -f1 "$OUT/SHA256SUMS")" --arg xcode "$(xcodebuild -version | tr '\n' ' ')" \
  --arg runs "${GITHUB_SERVER_URL:+$GITHUB_SERVER_URL/${GITHUB_REPOSITORY:-}/actions/runs/}" --arg built "${GITHUB_RUN_ID:-}" \
  --arg tested "${KUDOS_TESTED_BY:-${GITHUB_RUN_ID:-}}" \
  '{version: $version, build: $build, commit: $commit, branch: $branch, file: $file, sha256: $sha256,
    xcode: ($xcode | rtrimstr(" ")), tested_by: ($runs + $tested), built_by: ($runs + $built), signed: false}' | tee "$OUT/build.json"
{
  echo "### Installable build"
  echo
  echo "| Version | Build | Commit | SHA-256 |"
  echo "|---|---|---|---|"
  echo "| $version | $build | \`$commit\` | \`$(cut -d' ' -f1 "$OUT/SHA256SUMS")\` |"
  echo
  echo "It isn't signed: AltStore, Sideloadly or SideStore sign it with your own Apple ID."
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
