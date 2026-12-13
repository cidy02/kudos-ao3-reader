#!/bin/sh
# T-686: capture up to 10 AO3 pages, signed out, for a writer who needs a page's real shape
# that otwarchive's source can't settle. Runs only KudosTests/AO3LiveCaptureTests in the iOS
# Simulator, with its own DerivedData, so every request goes through AO3Client (shared slot,
# pacing, maintenance hold, feature=fixture-capture User-Agent). Pages are saved unmodified to
# ~/Kudos_App/ao3-captures/<name>.html with <name>.json beside each. Never commit a capture.
#
#   Scripts/ao3-capture.sh <name> <url> [<name> <url> ...]
#
# KUDOS_AO3_CAPTURE_FORCE=1   replace a capture already saved today
# KUDOS_AO3_CAPTURE_DIR       another absolute destination (still never inside a repository)
# KUDOS_AO3_CAPTURE_SIMULATOR_UDID (or KUDOS_CASEFOLD_SIMULATOR_UDID)  the simulator to use
# KUDOS_AO3_CAPTURE_DERIVED_DATA  build folder (default: under $TMPDIR, kept between runs)
set -eu

usage() {
  echo "Usage: $0 <name> <url> [<name> <url> ...]   (at most 10 pages)" >&2
  exit 64
}

if [ "$#" -lt 2 ] || [ $(($# % 2)) -ne 0 ] || [ "$#" -gt 20 ]; then
  usage
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
UDID="${KUDOS_AO3_CAPTURE_SIMULATOR_UDID:-${KUDOS_CASEFOLD_SIMULATOR_UDID:-}}"
if [ -z "$UDID" ]; then
  echo "Set KUDOS_AO3_CAPTURE_SIMULATOR_UDID to an available iOS Simulator UDID." >&2
  exit 64
fi
DEST="${KUDOS_AO3_CAPTURE_DIR:-$HOME/Kudos_App/ao3-captures}"
case "$DEST" in
  /*) ;;
  *) echo "KUDOS_AO3_CAPTURE_DIR must be an absolute path." >&2; exit 64 ;;
esac
BUILD_ROOT="${KUDOS_AO3_CAPTURE_DERIVED_DATA:-${TMPDIR:-/tmp}/kudos-ao3-capture-derived-data-$UDID}"

PAGES=
while [ "$#" -gt 0 ]; do
  NAME=$1
  URL=$2
  shift 2
  case "$NAME$URL" in
    *[[:space:]]*) echo "Names and URLs may not contain spaces: $NAME $URL" >&2; exit 64 ;;
  esac
  case "$NAME" in
    ""|*=*) echo "Invalid capture name: $NAME" >&2; exit 64 ;;
  esac
  PAGES="${PAGES:+$PAGES }$NAME=$URL"
done

# The test re-checks everything (count, names, host, paths, destination, today's captures)
# before its first request; these variables reach it through xcodebuild's TEST_RUNNER_ prefix.
export TEST_RUNNER_KUDOS_AO3_CAPTURE="$PAGES"
export TEST_RUNNER_KUDOS_AO3_CAPTURE_DIR="$DEST"
if [ -n "${KUDOS_AO3_CAPTURE_FORCE:-}" ] && [ "${KUDOS_AO3_CAPTURE_FORCE}" != "0" ]; then
  export TEST_RUNNER_KUDOS_AO3_CAPTURE_FORCE=1
fi

LOG="$(mktemp "${TMPDIR:-/tmp}/kudos-ao3-capture-log.XXXXXX")"
trap 'rm -f "$LOG"' EXIT

xcrun simctl bootstatus "$UDID" -b >/dev/null
STATUS=0
xcodebuild test \
  -project "$ROOT/AO3_App_OpenSource.xcodeproj" \
  -scheme AO3_App_OpenSource \
  -destination "id=$UDID" \
  -derivedDataPath "$BUILD_ROOT" \
  -only-testing:KudosTests/AO3LiveCaptureTests \
  -parallel-testing-enabled NO \
  CODE_SIGNING_ALLOWED=NO >"$LOG" 2>&1 || STATUS=$?

SAVED=$(grep -o 'AO3_CAPTURE_SAVED .*' "$LOG" | sort -u || true)
if [ -n "$SAVED" ]; then
  echo "Saved:"
  printf '%s\n' "$SAVED" | while read -r _ HTML JSON; do
    echo "  $HTML"
    echo "  $JSON"
  done
fi
if [ "$STATUS" -ne 0 ]; then
  grep -E 'error:|failed|Retry-After|Capture stopped|AO3 answered' "$LOG" | tail -20 >&2 || true
  echo "ao3-capture: xcodebuild exited $STATUS; nothing more was captured." >&2
  exit "$STATUS"
fi
if [ -z "$SAVED" ]; then
  echo "ao3-capture: the test ran but reported no saved page (was it skipped?)." >&2
  exit 1
fi
