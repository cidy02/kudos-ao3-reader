#!/bin/sh
# The whole definition-of-done as one command (docs/AGENT_ONBOARDING.md):
#   invariants → binding drift → lint → full iOS suite → macOS build →
#   whitespace check.
# Agents: run this before claiming any change is done. Pass a booted simulator
# UDID, or set KUDOS_CASEFOLD_SIMULATOR_UDID, so the case-sensitive test harness
# can mount inside the app container.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SIMULATOR_UDID="${1:-${KUDOS_CASEFOLD_SIMULATOR_UDID:-}}"
if [ -z "$SIMULATOR_UDID" ]; then
    echo "Usage: KUDOS_CASEFOLD_SIMULATOR_UDID=<udid> $0 [udid]" >&2
    exit 64
fi

# Vendor/ is gitignored (downloaded binaries), so a fresh clone or a new git
# worktree has none — and without it the run dies four minutes in, at the
# test build, with "There is no XCFramework found at ...", which reads like a
# project misconfiguration rather than a missing prerequisite. Fail up front
# with the command that fixes it instead.
if [ ! -d "$ROOT/Vendor/PDFium.xcframework" ] || [ ! -d "$ROOT/Vendor/PDFium/include" ]; then
    echo "verify: missing Vendor/PDFium.xcframework (gitignored — it is downloaded, not cloned)." >&2
    echo "        Fetch it once with:  Scripts/fetch-pdfium.sh" >&2
    exit 1
fi

# Packages/ is gitignored too. A missing or stale FluidAudio tree (an older
# patch) fails the build late with a missing KokoroAneEnglishTextFrontend, so
# check the fetch stamp up front.
"$ROOT/Scripts/fetch-fluidaudio.sh" --check

echo "== 1/6 invariants =="
"$ROOT/Scripts/check-invariants.sh"
"$ROOT/Scripts/test-fetch-scripts.sh"

echo "== 2/6 binding drift =="
"$ROOT/Scripts/test-binding-drift.sh"
"$ROOT/Scripts/check-binding-drift.sh"

echo "== 3/6 lint =="
"$ROOT/Scripts/lint.sh"

echo "== 4/6 iOS test suite ($SIMULATOR_UDID) =="
KUDOS_CASEFOLD_SIMULATOR_UDID="$SIMULATOR_UDID" "$ROOT/Scripts/test.sh"

echo "== 5/6 macOS build + Release entitlements =="
# WPD-2: the pbxproj + entitlements-file half must run in the local DoD
# path, not only in dormant CI. build-macos.sh also builds Release and
# invokes the product half against Kudos.app.
"$ROOT/Scripts/check-macos-release-entitlements.sh"
"$ROOT/Scripts/build-macos.sh"

echo "== 6/6 whitespace =="
git -C "$ROOT" diff --check
echo "verify: ALL GREEN"
