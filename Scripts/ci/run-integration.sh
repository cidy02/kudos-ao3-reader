#!/bin/bash
# Runs the tests that need an AO3: the app, unchanged, against the made-up one in Scripts/ci/fake-ao3. First the
# journeys through the app's own code (`integration`), then one evening done by hand on the screen (`screen`).
#
#   Scripts/ci/run-integration.sh <products.tar.zst> <output directory>
#
# The app asks for https://archiveofourown.org as it always does. On this Mac that name leads to the Mac itself
# (Scripts/ci/block-ao3.sh), where a server with a certificate made for this run answers. Only this run's simulator
# trusts that certificate, and both are gone afterwards. Nothing starts unless every one of AO3's names leads here,
# and no test starts before this run's own server has answered under AO3's name.
#
# A test that is skipped here fails the run: it is skipped when it can't find the made-up AO3, and then it
# has proved nothing.
set -euo pipefail

PRODUCTS="$1"
mkdir -p "$2"
OUT="$(cd "$2" && pwd)"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d "${RUNNER_TEMP:-/tmp}/kudos-integration.XXXXXX")"
AO3=https://archiveofourown.org
case "$PRODUCTS" in /*) ;; *) PRODUCTS="$PWD/$PRODUCTS" ;; esac
cd "$ROOT"
udid=""

# shellcheck disable=SC2329 # the trap below calls it
clean_up() {
  if [ -s "$WORK/server.pid" ]; then sudo -n kill "$(cat "$WORK/server.pid")" 2> /dev/null || true; fi
  # The simulator trusts a certificate for AO3's name, so it doesn't outlive the run.
  if [ -n "$udid" ]; then xcrun simctl delete "$udid" || true; fi
  rm -rf "$WORK"
}
trap clean_up EXIT

Scripts/ci/block-ao3.sh --check

mkdir "$WORK/certificate"
Scripts/ci/fake-ao3/make-certificate.sh "$WORK/certificate"
authority="$WORK/certificate/ca.pem"
marker="$(uuidgen)"

# Port 443 needs root. The shell notes its own number and then becomes the server.
# shellcheck disable=SC2016,SC2024 # the inner shell expands it, and the log is ours to write
sudo -n sh -c 'echo $$ > "$1"; shift; exec "$@"' sh "$WORK/server.pid" "$(command -v python3)" -B \
  Scripts/ci/fake-ao3/server.py --cert "$WORK/certificate/leaf.pem" --key "$WORK/certificate/leaf.key" \
  --marker "$marker" > "$OUT/fake-ao3.log" 2>&1 &

ask() { curl --noproxy '*' --cacert "$authority" --silent --show-error --max-time 5 "$AO3/__fake__/$1"; }
answer=""
for _ in $(seq 20); do
  answer="$(ask hello 2> "$WORK/curl.log" | jq -r .marker 2> /dev/null || true)"
  [ "$answer" != "$marker" ] || break
  sleep 0.5
done
if [ "$answer" != "$marker" ]; then
  echo "::error::the made-up AO3 doesn't answer under AO3's name on this Mac"
  cat "$WORK/curl.log" "$OUT/fake-ao3.log"
  exit 1
fi
echo "the made-up AO3 answers at $AO3"

# shellcheck source=Scripts/ci/simulator.sh
. Scripts/ci/simulator.sh
new_simulator "Kudos CI integration"
xcrun simctl keychain "$udid" add-root-cert "$authority"

status=0
export KUDOS_CI_UDID="$udid"
TEST_RUNNER_KUDOS_FAKE_AO3="$marker" Scripts/ci/run-tests.sh "$PRODUCTS" "$OUT" integration || status=$?
TEST_RUNNER_KUDOS_MADE_UP_AO3=1 Scripts/ci/run-tests.sh "$PRODUCTS" "$OUT" screen || status=$?

# Another try at signing in is for a slow Mac (IntegrationSupport.swift). It doesn't fail the run, but it is told.
grep -h 'SLOW SIGN-IN' "$OUT"/test-*.log || true

echo "What the app asked the made-up AO3 (times, method, address, answer):"
ask summary | tee "$OUT/fake-ao3-requests.txt" || status=1
if [ ! -s "$OUT/fake-ao3-requests.txt" ]; then
  echo "::error::the app never asked the made-up AO3 for anything"
  status=1
fi
# The evening on the screen would show nothing of it.
if grep ' unknown$' "$OUT/fake-ao3-requests.txt"; then
  echo "::error::the app asked for pages that the made-up AO3 doesn't know (above)"
  status=1
fi

idle="$(jq -r '.tests | to_entries[] | select(.value.result == "Skipped") | .key' \
  "$OUT"/results-integration.json "$OUT"/results-screen.json 2> /dev/null || true)"
if [ -n "$idle" ]; then
  printf '::error::a test was skipped: %s\n' "$idle"
  status=1
fi
exit "$status"
