#!/bin/bash
# Asks the public lists of known vulnerabilities about every package Kudos is built from.
#
#   Scripts/ci/advisories.sh
#
# Writes `advisories=none`, `found` or `unknown` for the workflow, and answers 0 in each case: a new advisory about an
# old package is news and not the fault of whoever pushed last, so it warns on every branch. A build is handed out
# only with `none` (ci.yml, "Installable build"). On GitHub it says only how many there are, because anyone can read the
# log; run it yourself for the list (Scripts/ci/tools.sh has the two tools it needs on Linux). For one that doesn't matter here, add its id with the reason to
# osv-scanner.toml or kudos-mail-core/deny.toml.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit

list="$(mktemp)"
trap 'rm -f "$list"' EXIT
answer=none
osv-scanner scan source --config osv-scanner.toml \
  --lockfile kudos-mail-core/Cargo.lock \
  --lockfile editor-core/package-lock.json \
  --lockfile AO3_App_OpenSource.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved > "$list" 2>&1
case $? in
  0) ;;
  1) answer=found ;;
  *) answer=unknown ;;
esac

rust="$(cd kudos-mail-core && cargo deny --format json check advisories 2>&1)"
status=$?
printf '%s\n' "$rust" | jq -rR 'fromjson? | select(.type == "diagnostic") | .fields | "\(.severity): \(.message)"' | sort -u >> "$list"
if [ "$status" -ne 0 ]; then
  if printf '%s\n' "$rust" | jq -eRn '[inputs | fromjson? | .fields.advisory? // empty] | length > 0' > /dev/null; then
    answer=found
  else
    printf '%s\n' "$rust" | tail -5 >> "$list"
    [ "$answer" = found ] || answer=unknown
  fi
fi

if [ -n "${GITHUB_ACTIONS:-}" ]; then
  echo "$(grep -c 'https://osv.dev/' "$list") known vulnerabilities (run Scripts/ci/advisories.sh yourself for the list)"
else
  cat "$list"
fi
case "$answer" in
  found) echo "::warning::a package Kudos is built from has a known vulnerability: no build is handed out until it's updated or judged" ;;
  unknown) echo "::warning::the lists of known vulnerabilities didn't answer: no build is handed out until they do" ;;
esac
echo "advisories=$answer" | tee -a "${GITHUB_OUTPUT:-/dev/null}"
