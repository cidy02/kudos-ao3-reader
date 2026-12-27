#!/bin/bash
# Times Kudos with a big invented library, and records what it spends its time on.
# Read Scripts/speed/README.md first. Everything it makes goes under $KUDOS_SPEED_HOME.
#
#   speed.sh build   NAME REF                 build REF (plus this harness) for the simulator, optimized
#   speed.sh library WORKS NAME               make the invented library once, with build NAME
#   speed.sh runs    OUT ROUNDS NAME [NAME…]  time the builds in turns; prints the comparison
#                                             (NAME-again times build NAME a second time, to show chance)
#   speed.sh record  OUT NAME                 one Time Profiler recording, folded into a small file
#
# It deletes no folder. Each `runs` and `record` needs an OUT that doesn't exist yet.
set -euo pipefail

HARNESS="$(cd "$(dirname "$0")/../.." && pwd)"
HOME_DIR="${KUDOS_SPEED_HOME:-$HOME/Kudos_App/speed}"
DONOR="${KUDOS_SPEED_DONOR:-$HARNESS}"          # a checkout that has Vendor/, Packages/ and build/ filled
DEVICE_NAME="${KUDOS_SPEED_DEVICE:-Kudos Speed}"
DEVICE_TYPE="${KUDOS_SPEED_DEVICE_TYPE:-iPhone 17}"
BUNDLE=com.cidy02.Kudos.speed
WORKS="${KUDOS_SPEED_WORKS:-10000}"

say() { printf '%s\n' "$*" >&2; }
die() { say "speed.sh: $*"; exit 1; }

# ---- builds ------------------------------------------------------------------------------------------

build() {
  local name="$1" ref="$2" tree="$HOME_DIR/builds/$1/tree" harness part commit
  mkdir -p "$HOME_DIR/builds/$name"
  harness="$(git -C "$HARNESS" rev-parse HEAD)"
  commit="$(git -C "$HARNESS" rev-parse "$ref")"
  if [ ! -d "$tree" ]; then
    git -C "$HARNESS" worktree add --detach "$tree" "$commit" >&2
  else
    git -C "$tree" checkout -q --detach "$commit"
  fi
  # The same harness goes on every build, so a build differs from another only by its own change.
  if ! git -C "$tree" merge-base --is-ancestor "$harness" HEAD 2>/dev/null; then
    git -C "$tree" -c user.name=speed -c user.email=speed@localhost merge -q --no-edit "$harness" >&2 \
      || die "$ref and the harness conflict: resolve in $tree"
  fi
  for part in Vendor/MuPDF.xcframework build/KudosMail.xcframework Packages/FluidAudio; do
    [ -e "$tree/$part" ] && continue
    [ -e "$DONOR/$part" ] || die "missing $DONOR/$part (set KUDOS_SPEED_DONOR to a checkout that has it)"
    mkdir -p "$(dirname "$tree/$part")"
    cp -Rc "$DONOR/$part" "$tree/$part" 2>/dev/null || cp -R "$DONOR/$part" "$tree/$part"
  done
  # Gitignored, and read by the app target alone, so packages compile exactly as they ship.
  printf 'OTHER_SWIFT_FLAGS = $(inherited) -DKUDOS_SPEED\n' > "$tree/Config/LocalSigning.xcconfig"
  say "building $name ($ref, ${commit:0:9})"
  if ! ( cd "$tree" && xcodebuild build \
      -project AO3_App_OpenSource.xcodeproj -scheme AO3_App_OpenSource -configuration Release \
      -destination 'generic/platform=iOS Simulator' \
      -derivedDataPath "$HOME_DIR/builds/$name/derived" -clonedSourcePackagesDirPath "$HOME_DIR/packages" \
      -skipPackagePluginValidation -skipMacroValidation \
      ARCHS=arm64 CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM= KUDOS_BUNDLE_ID="$BUNDLE" \
      > "$HOME_DIR/builds/$name/build.log" 2>&1 ); then
    grep -E "error:" "$HOME_DIR/builds/$name/build.log" | sort -u | head -40 >&2 || true
    die "$name did not build; log: $HOME_DIR/builds/$name/build.log"
  fi
  # Building rewrites the project file cosmetically.
  git -C "$tree" checkout -q -- AO3_App_OpenSource.xcodeproj 2>/dev/null || true
  printf '%s %s\n' "$commit" "$ref" > "$HOME_DIR/builds/$name/commit.txt"
  say "built $name"
}

# "base-again" is build "base" under a second name: what those two differ by is chance.
app_of() {
  local name="${1%-again}" app
  app="$HOME_DIR/builds/${name:?}/derived/Build/Products/Release-iphonesimulator/Kudos.app"
  [ -d "$app" ] || die "no build named $1"
  printf '%s' "$app"
}

# ---- simulator ---------------------------------------------------------------------------------------

UDID=""
device() {
  [ -n "$UDID" ] && return
  UDID="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
name = sys.argv[1]
found = [d["udid"] for ds in json.load(sys.stdin)["devices"].values() for d in ds if d["name"] == name]
print(found[0] if found else "")' "$DEVICE_NAME")"
  if [ -z "$UDID" ]; then
    local runtime
    runtime="$(xcrun simctl list runtimes -j | python3 -c '
import json, sys
runs = [r for r in json.load(sys.stdin)["runtimes"] if r.get("isAvailable") and "iOS" in r["name"]]
# Some runtimes serve a single device and share a version with the general one; those have longer names.
print(max(runs, key=lambda r: ([int(p) for p in r["version"].split(".")], -len(r["identifier"])))["identifier"])')"
    UDID="$(xcrun simctl create "$DEVICE_NAME" "$DEVICE_TYPE" "$runtime")"
  fi
  xcrun simctl bootstatus "$UDID" -b > /dev/null
}

# Sets DATA to the speed app's own folder in the simulator, or stops the script. What follows replaces files
# in there, so it must be exactly that folder.
DATA=""
find_data() {
  DATA="$(xcrun simctl get_app_container "$UDID" "$BUNDLE" data)" || die "the speed app isn't installed"
  case "$DATA" in
    */CoreSimulator/Devices/"$UDID"/data/Containers/Data/Application/????????-*) ;;
    *) die "unexpected container: $DATA" ;;
  esac
}

quit_app() { xcrun simctl terminate "$UDID" "$BUNDLE" > /dev/null 2>&1 || true; }

# launch SECONDS FILE ARGS… : starts the app and waits for it to write Documents/speed/FILE. When it doesn't, what
# the app was doing is left in $HOME_DIR/trouble.
launch() {
  local limit="$1" file="$2" waited=0 pid; shift 2
  find_data
  rm -f "${DATA:?}/Documents/speed/${file:?}"
  pid="$(xcrun simctl launch "$UDID" "$BUNDLE" "$@" | awk '{print $NF}')"
  while [ ! -s "$DATA/Documents/speed/$file" ]; do
    if [ -s "$DATA/Documents/speed/seed-failed.txt" ]; then die "$(cat "$DATA/Documents/speed/seed-failed.txt")"; fi
    sleep 1; waited=$((waited + 1))
    if ! kill -0 "$pid" 2>/dev/null; then
      sleep 2
      [ -s "$DATA/Documents/speed/$file" ] && break
      trouble "$pid" "$file" "the app quit after $waited s"; return 1
    fi
    if [ "$waited" -ge "$limit" ]; then trouble "$pid" "$file" "no $file after $limit s"; quit_app; return 1; fi
  done
  sleep 1
}

trouble() {
  local pid="$1" file="$2" what="$3" to
  to="$HOME_DIR/trouble/$(date +%H%M%S)-$file"
  mkdir -p "$to"
  say "  $what (details in $to)"
  echo "$what" > "$to/what.txt"
  if kill -0 "$pid" 2>/dev/null; then
    sample "$pid" 10 -mayDie -file "$to/sample.txt" > /dev/null 2>&1 || true
    xcrun simctl io "$UDID" screenshot "$to/screen.png" > /dev/null 2>&1 || true
  else
    sleep 15
    find "$HOME/Library/Logs/DiagnosticReports" -name 'Kudos*' -mmin -5 -exec cp {} "$to/" \; 2>/dev/null || true
  fi
  cp "$DATA/Documents/speed/so-far.txt" "$to/" 2>/dev/null || true
}

KEPT="$HOME_DIR/library-$WORKS"

library() {
  local app; app="$(app_of "$2")"
  WORKS="$1"; KEPT="$HOME_DIR/library-$WORKS"
  device; quit_app
  xcrun simctl uninstall "$UDID" "$BUNDLE" 2>/dev/null || true
  xcrun simctl install "$UDID" "$app"
  say "making a library of $WORKS works"
  launch 3600 seeded.txt -KudosSpeed seed -KudosSpeedWorks "$WORKS" || die "seeding took over an hour"
  say "$(cat "$DATA/Documents/speed/seeded.txt"), $(du -sh "$DATA" | cut -f1)"
  # Twice, so that whatever the first launch left for the next one is over too.
  launch 900 prepared.txt -KudosSpeed prepare || die "the first launch never settled"
  launch 900 prepared.txt -KudosSpeed prepare || die "the second launch never settled"
  find_data
  mkdir -p "$KEPT"
  rsync -a --delete "${DATA:?}/" "${KEPT:?}/"
  date +%F > "$KEPT.day"
  say "kept in $KEPT ($(du -sh "$KEPT" | cut -f1))"
}

# Puts back the kept library, so each run starts from the same bytes whatever the last one saved.
restore() {
  local app; app="$(app_of "$1")"
  [ -d "$KEPT/Library" ] || die "no library yet: run speed.sh library $WORKS NAME"
  [ "$(cat "$KEPT.day")" = "$(date +%F)" ] || say "note: this library was made on $(cat "$KEPT.day"), so its 'today' has passed (for every build alike)"
  xcrun simctl install "$UDID" "$app"
  find_data
  rsync -a --delete --exclude '.com.apple.mobile_container_manager.metadata.plist' "${KEPT:?}/" "${DATA:?}/"
  sleep 3
}

# A Mac that just started a simulator is busy with other things for minutes. Waits for that to pass, ten at most.
calm() {
  local waited=0
  while [ "$waited" -lt 600 ] && awk -v load="$(load)" -v cores="$(sysctl -n hw.ncpu)" 'BEGIN { exit !(load > cores * 2) }'; do
    sleep 10; waited=$((waited + 10))
  done
  [ "$waited" -eq 0 ] || say "  waited $waited s for this Mac to calm down (load $(load))"
}

load() { sysctl -n vm.loadavg | tr -d '{}' | awk '{print $1}'; }

one_run() {
  local name="$2" round="$3" dir="$1/$2/$3" before
  mkdir -p "$dir"
  quit_app; restore "$name"
  # The first launch after an install is slow for the system's own reasons.
  xcrun simctl launch "$UDID" "$BUNDLE" -KudosSpeed warm > /dev/null 2>&1 || true
  sleep 3; calm
  before="$(load)"
  if ! launch 1500 times.json -KudosSpeed tour -KudosSpeedLabel "$name" -KudosSpeedPictures YES \
      ${KUDOS_SPEED_ONLY:+-KudosSpeedOnly "$KUDOS_SPEED_ONLY"}; then
    say "  $name round $round: no result (crash or hang)"; return 0
  fi
  cp "$DATA/Documents/speed/"* "$dir/"
  # Leave the app the way a person does. What it saves then is its own doing, and the next lines check it.
  xcrun simctl launch "$UDID" com.apple.Preferences > /dev/null 2>&1 || true
  sleep 6; quit_app
  printf '%s %s\n' "$before" "$(load)" > "$dir/load.txt"
  if launch 300 check.txt -KudosSpeed check; then cp "$DATA/Documents/speed/check.txt" "$dir/"; fi
}

# Every round runs each build once. Odd rounds go forwards and even ones backwards, and the build that starts
# moves on, so heat, caches and other work on this Mac can't favor one side.
runs() {
  local out="$1" rounds="$2" name round index at count; shift 2
  local names=("$@"); count=$#
  [ ! -e "$out" ] || die "$out exists; name a new folder"
  for name in "${names[@]}"; do app_of "$name" > /dev/null; done
  device; mkdir -p "$out"
  for round in $(seq 1 "$rounds"); do
    for index in $(seq 0 $((count - 1))); do
      if [ $((round % 2)) -eq 1 ]; then at=$(((index + round / 2) % count)); else at=$(((count - 1 - index + round / 2) % count)); fi
      say "round $round of $rounds: ${names[$at]}"
      one_run "$out" "${names[$at]}" "$round"
    done
  done
  for name in "${names[@]}"; do cp "$HOME_DIR/builds/${name%-again}/commit.txt" "$out/$name/" 2>/dev/null || true; done
  echo "$rounds" > "$out/rounds.txt"
  python3 "$HARNESS/Scripts/speed/compare.py" "$out" "${names[@]}" | tee "$out/summary.txt" || say "  not every build could be judged; see above"
}

# ---- recording ---------------------------------------------------------------------------------------

record() {
  local out="$1" name="$2" pid tracer waited=0 seconds="${KUDOS_SPEED_SECONDS:-600}"
  [ ! -e "$out" ] || die "$out exists; name a new folder"
  device; mkdir -p "$out"; quit_app; restore "$name"; calm
  # The app sleeps before its first line of work until the recording is under way.
  rm -f "${DATA:?}/Documents/speed/go"
  pid="$(xcrun simctl launch "$UDID" "$BUNDLE" -KudosSpeed tour -KudosSpeedLabel "$name" -KudosSpeedMarks YES \
    -KudosSpeedHold YES ${KUDOS_SPEED_ONLY:+-KudosSpeedOnly "$KUDOS_SPEED_ONLY"} | awk '{print $NF}')"
  xcrun xctrace record --template 'Time Profiler' --device "$UDID" --attach "$pid" --time-limit "${seconds}s" \
    --output "$out/$name.trace" --no-prompt > "$out/$name.xctrace.log" 2>&1 &
  tracer=$!
  while [ "$waited" -lt 110 ] && kill -0 "$tracer" 2>/dev/null \
      && ! grep -q "Starting recording" "$out/$name.xctrace.log"; do sleep 1; waited=$((waited + 1)); done
  sleep 3; touch "$DATA/Documents/speed/go"
  # xctrace ends with the app, and may say so with an error although the recording is whole.
  wait "$tracer" || true
  if [ -d "$out/$name.trace" ]; then
    xcrun xctrace export --input "$out/$name.trace" \
      --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' --output "$out/$name.xml"
    find_data; cp "$DATA/Documents/speed/times.json" "$out/$name.recorded-times.json" 2>/dev/null || true
    python3 "$HARNESS/Scripts/speed/flame.py" fold "$out/$name.xml" "$out/$name.folded.json.gz" \
      "$out/$name.recorded-times.json"
  else
    # Without Instruments, sample(1) still gives the call tree, but not cut into steps.
    say "xctrace could not record: $(tail -2 "$out/$name.xctrace.log" | tr '\n' ' '); using sample"
    quit_app; restore "$name"
    pid="$(xcrun simctl launch "$UDID" "$BUNDLE" -KudosSpeed tour \
      ${KUDOS_SPEED_ONLY:+-KudosSpeedOnly "$KUDOS_SPEED_ONLY"} | awk '{print $NF}')"
    sample "$pid" 200 1 -mayDie -file "$out/$name.sample.txt" > /dev/null
    python3 "$HARNESS/Scripts/speed/flame.py" fold "$out/$name.sample.txt" "$out/$name.folded.json.gz"
  fi
  python3 "$HARNESS/Scripts/speed/flame.py" top "$out/$name.folded.json.gz" > "$out/$name.top.txt"
  if ! grep -q "main thread" "$out/$name.top.txt"; then
    say "  the recording holds no samples that flame.py could read; its export begins:"
    head -c 7000 "$out/$name.xml" >&2 || true
    xcrun xctrace export --input "$out/$name.trace" --toc | head -80 >&2 || true
  fi
}

command="${1:-}"; [ $# -gt 0 ] && shift
case "$command" in
  build) [ $# -eq 2 ] || die "build NAME REF"; build "$@" ;;
  library) [ $# -eq 2 ] || die "library WORKS NAME"; library "$@" ;;
  runs) [ $# -ge 3 ] || die "runs OUT ROUNDS NAME [NAME…]"; runs "$@" ;;
  record) [ $# -eq 2 ] || die "record OUT NAME"; record "$@" ;;
  *) sed -n '2,12p' "$0"; exit 64 ;;
esac
