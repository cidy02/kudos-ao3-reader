#!/bin/bash
# Asks the public lists of known vulnerabilities about every package Kudos is built from.
#
#   Scripts/ci/advisories.sh
#
# Writes `advisories=none`, `found` or `unknown` for the workflow, and answers 0 in each case: a new advisory about an
# old package is news and not the fault of whoever pushed last, so it warns on every branch. A build is handed out
# only with `none` (ci.yml, "Installable build").
#
# On GitHub it says only how many there are, because anyone can read the log; run it yourself for the list
# (Scripts/ci/tools.sh has the two tools it needs on Linux). For one that doesn't matter here, add its id with the
# reason to osv-scanner.toml, and a Rust one to kudos-mail-core/deny.toml as well.
set -uo pipefail
cd "$(dirname "$0")/../.." || exit

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
list="$work/list"

# MuPDF and FluidAudio are fetched by scripts of their own, so no lock file names them: they are asked about by commit.
# The lists know the holes in MuPDF's own code that way, but not those in the libraries it brings along.
commit() { sed -nE "s/^$2=\"?([0-9a-f]{40})\"?$/\1/p" "$1"; }
mupdf="$(commit Scripts/build-mupdf.sh MUPDF_COMMIT)"
fluidaudio="$(commit Scripts/fetch-fluidaudio.sh COMMIT)"
if [ -z "$mupdf" ] || [ -z "$fluidaudio" ]; then
  echo "::error::advisories.sh: no commit in build-mupdf.sh or fetch-fluidaudio.sh" >&2
  exit 1
fi
jq -n --arg mupdf "$mupdf" --arg fluidaudio "$fluidaudio" '{results: [{packages: [
  {package: {name: "github.com/ArtifexSoftware/mupdf", commit: $mupdf}},
  {package: {name: "github.com/FluidInference/FluidAudio", commit: $fluidaudio}}]}]}' > "$work/commits.json"

answer=none
osv-scanner scan source --config osv-scanner.toml \
  --lockfile kudos-mail-core/Cargo.lock \
  --lockfile editor-core/package-lock.json \
  --lockfile AO3_App_OpenSource.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved \
  --lockfile "osv-scanner:$work/commits.json" > "$list" 2>&1
case $? in
  0) ;;
  1) answer=found ;;
  *) answer=unknown ;;
esac

rust="$(cd kudos-mail-core && cargo deny --workspace --format json check advisories 2>&1)"
status=$?
printf '%s\n' "$rust" | jq -rR 'fromjson? | select(.type == "diagnostic") | .fields | "\(.severity): \(.message)"' \
  | sort -u >> "$list"
if [ "$status" -ne 0 ]; then
  if printf '%s\n' "$rust" | jq -eRn '[inputs | fromjson? | .fields.advisory? // empty] | length > 0' > /dev/null; then
    answer=found
  else
    printf '%s\n' "$rust" | tail -5 >> "$list"
    [ "$answer" = found ] || answer=unknown
  fi
fi

if [ -n "${GITHUB_ACTIONS:-}" ]; then
  echo "Named by osv.dev: $(grep -c 'https://osv.dev/' "$list"), by the Rust list: $(printf '%s\n' "$rust" \
    | jq -rR 'fromjson? | .fields | select(.severity == "error") | .advisory.id // empty' | sort -u | grep -c .)." \
    "Run Scripts/ci/advisories.sh yourself to see them"
else
  cat "$list"
fi
case "$answer" in
  found) echo "::warning::a package Kudos is built from has a known vulnerability: no build is handed out until it's updated or judged" ;;
  unknown) echo "::warning::the lists of known vulnerabilities didn't answer: no build is handed out until they do" ;;
esac
echo "advisories=$answer" | tee -a "${GITHUB_OUTPUT:-/dev/null}"
