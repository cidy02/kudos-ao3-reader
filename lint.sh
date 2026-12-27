#!/bin/bash
# The checks that need no Mac: SwiftLint against the branch's own baseline, and the invariants.
set -uo pipefail
bad=0
mkdir -p "$RUNNER_TEMP/swiftlint"
curl -fsSL --retry 3 -o "$RUNNER_TEMP/swiftlint.zip" \
  https://github.com/realm/SwiftLint/releases/download/0.65.1/swiftlint_linux_amd64.zip
echo "caeed6f4a679c35539ffaf124f6c4ab4a8416917f7d8796279dc52b74026059d  $RUNNER_TEMP/swiftlint.zip" \
  | sha256sum -c --quiet || exit 1
unzip -q "$RUNNER_TEMP/swiftlint.zip" -d "$RUNNER_TEMP/swiftlint"
lint="$RUNNER_TEMP/swiftlint/swiftlint-static"
cd src || exit 1
echo "== lint =="
"$lint" lint --quiet kudos-ao3-reader --baseline .swiftlint-baseline.json > "$RUNNER_TEMP/lint.txt" 2>&1 || bad=1
grep "error:" "$RUNNER_TEMP/lint.txt" | sed "s#$PWD/##" || echo "no new lint errors"
grep -c "warning:" "$RUNNER_TEMP/lint.txt"
echo "== invariants =="
sh Scripts/check-invariants.sh || bad=1
if [ "$bad" != 0 ]; then
  "$lint" lint --quiet kudos-ao3-reader --write-baseline "$RUNNER_TEMP/baseline.json" > /dev/null 2>&1
  echo "BASELINE-START"; gzip -9 -c "$RUNNER_TEMP/baseline.json" | base64 -w 4000; echo "BASELINE-END"
fi
exit "$bad"
