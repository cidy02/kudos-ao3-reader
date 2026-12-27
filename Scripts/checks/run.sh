#!/bin/sh
# Runs every small check in this folder on the repository, or proves that each one works. README.md says how to add
# one.
#
#   Scripts/checks/run.sh               every check, on the repository
#   Scripts/checks/run.sh --self-test   every check, on its own samples: the good ones must pass, the bad ones must not
#   Scripts/checks/run.sh [--self-test] <name>...   only these
#
# A check answers 0 (nothing found) or 1 (found it). Any other answer is a broken check, and that fails too.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
SELF_TEST=no
if [ "${1:-}" = --self-test ]; then SELF_TEST=yes; shift; fi
failed=0
ran=0

fault() {
  failed=1
  echo "$1" >&2
  if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::error::$1"; fi
}

prove() { # <name>
  good=0
  bad=0
  for sample in "$HERE/$1"/samples/*/; do
    [ -d "$sample" ] || continue
    kind="$(basename "$sample")"
    said="$("$HERE/$1/check" "${sample%/}" 2>&1)"
    answer=$?
    case "$kind" in
      good*)
        good=$((good + 1))
        [ "$answer" -eq 0 ] || fault "$1: complains about its sample $kind, which is fine: $said" ;;
      bad*)
        bad=$((bad + 1))
        if [ ! -s "$sample/EXPECT" ]; then
          fault "$1: $kind needs a file EXPECT with words that the complaint must contain"
        elif [ "$answer" -ne 1 ]; then
          fault "$1: doesn't notice the mistake in its sample $kind (answered $answer): $said"
        elif ! printf '%s\n' "$said" | grep -qF -- "$(cat "$sample/EXPECT")"; then
          fault "$1: fails on $kind, but not for the reason in EXPECT: $said"
        fi ;;
      *) fault "$1: a sample's name starts with good or bad, not $kind" ;;
    esac
  done
  if [ "$good" -eq 0 ] || [ "$bad" -eq 0 ]; then
    fault "$1: has $good good and $bad bad samples; it needs at least one of each"
  else
    echo "$1: $good good and $bad bad samples behave"
  fi
}

if [ $# -eq 0 ]; then
  for folder in "$HERE"/*/; do set -- "$@" "$(basename "$folder")"; done
fi
for name in "$@"; do
  ran=$((ran + 1))
  if [ ! -x "$HERE/$name/check" ]; then
    fault "$name: Scripts/checks/$name/check is missing or can't be run (chmod +x)"
  elif [ "$SELF_TEST" = yes ]; then
    prove "$name"
  else
    said="$("$HERE/$name/check" "$ROOT" 2>&1)"
    case $? in
      0) echo "ok  $name" ;;
      1) fault "$name found:
$said" ;;
      *) fault "$name is broken: $said" ;;
    esac
  fi
done
[ "$ran" -gt 0 ] || fault "no check ran"
exit "$failed"
