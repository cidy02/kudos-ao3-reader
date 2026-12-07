#!/bin/sh
# Watch otwcode/otwarchive for template drift against docs/OTWARCHIVE_PINS.tsv.
# Talks to github.com only (never archiveofourown.org). POSIX sh, no extra deps.
#
# Usage:
#   Scripts/check-otwarchive-drift.sh [--cache DIR] [--manifest FILE]
#   Scripts/check-otwarchive-drift.sh --diff <area> [--cache DIR] [--manifest FILE]
#   Scripts/check-otwarchive-drift.sh --self-test
#
# Env overrides: OTWARCHIVE_CACHE, OTWARCHIVE_PINS, OTWARCHIVE_REPO_URL.
# Exit codes: 0 = no drift (or --diff / --self-test OK), 3 = drift detected,
#             2 = bad manifest or invalid args, 1 = git/network error.
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
MANIFEST="${OTWARCHIVE_PINS:-$ROOT/docs/OTWARCHIVE_PINS.tsv}"
CACHE="${OTWARCHIVE_CACHE:-$HOME/.cache/kudos-otwarchive}"
REPO_URL="${OTWARCHIVE_REPO_URL:-https://github.com/otwcode/otwarchive.git}"
TAB="$(printf '\t')"

MODE="check"
DIFF_AREA=""

usage() {
  cat >&2 <<'EOF'
Usage:
  check-otwarchive-drift.sh [--cache DIR] [--manifest FILE]
  check-otwarchive-drift.sh --diff <area> [--cache DIR] [--manifest FILE]
  check-otwarchive-drift.sh --self-test
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --diff)
      if [ "$#" -lt 2 ] || [ -z "$2" ]; then
        echo "check-otwarchive-drift: --diff requires an area name" >&2
        usage
        exit 2
      fi
      MODE="diff"
      DIFF_AREA="$2"
      shift 2
      ;;
    --cache)
      if [ "$#" -lt 2 ] || [ -z "$2" ]; then
        echo "check-otwarchive-drift: --cache requires a directory" >&2
        usage
        exit 2
      fi
      CACHE="$2"
      shift 2
      ;;
    --manifest)
      if [ "$#" -lt 2 ] || [ -z "$2" ]; then
        echo "check-otwarchive-drift: --manifest requires a file path" >&2
        usage
        exit 2
      fi
      MANIFEST="$2"
      shift 2
      ;;
    --self-test)
      MODE="self-test"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "check-otwarchive-drift: unknown argument: $1" >&2
      usage
      exit 2
      ;;
  esac
done

run_self_test() {
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/kudos-otwarchive-drift.XXXXXX")"
  trap 'rm -rf "$tmp"' EXIT

  origin="$tmp/origin"
  git init -q -b master "$origin"
  git -C "$origin" config uploadpack.allowFilter true
  mkdir -p "$origin/app/views/works" "$origin/app/views/comments"
  printf '<div id="work">v1</div>\n' > "$origin/app/views/works/show.html.erb"
  printf '<ol class="thread">v1</ol>\n' > "$origin/app/views/comments/_comment_thread.html.erb"
  git -C "$origin" add app/views
  git -C "$origin" -c user.name=Test -c user.email=test@example.invalid \
    -c commit.gpgSign=false -c core.hooksPath=/dev/null commit -qm "initial templates"
  pin1="$(git -C "$origin" rev-parse HEAD)"

  printf '<ol class="thread">v2</ol>\n' > "$origin/app/views/comments/_comment_thread.html.erb"
  git -C "$origin" add app/views/comments/_comment_thread.html.erb
  git -C "$origin" -c user.name=Test -c user.email=test@example.invalid \
    -c commit.gpgSign=false -c core.hooksPath=/dev/null commit -qm "update comment thread"
  pin2="$(git -C "$origin" rev-parse HEAD)"

  self="$SCRIPT_DIR/$(basename "$0")"
  cache="$tmp/cache"
  url="file://$origin"

  fail_test() {
    echo "check-otwarchive-drift --self-test: FAILED — $1" >&2
    exit 1
  }

  # 1. Clean manifest (work-page at pin1 is unchanged; comments at pin2 matches master) -> exit 0.
  m_ok="$tmp/ok.tsv"
  printf '# test manifest\narea\tswift files\totwarchive paths\tpinned commit\tnote\n' > "$m_ok"
  printf 'work-page\tA.swift\tapp/views/works/show.html.erb\t%s\tunchanged\n' "$pin1" >> "$m_ok"
  printf 'comments\tB.swift\tapp/views/comments/_comment_thread.html.erb\t%s\tat head\n' "$pin2" >> "$m_ok"

  set +e
  out="$(OTWARCHIVE_REPO_URL="$url" "$self" --cache "$cache" --manifest "$m_ok" 2>&1)"
  rc=$?
  set -e
  [ "$rc" -eq 0 ] || fail_test "clean run exited $rc (expected 0): $out"
  printf '%s\n' "$out" | grep -qx 'OK work-page' || fail_test "missing 'OK work-page': $out"
  printf '%s\n' "$out" | grep -qx 'OK comments' || fail_test "missing 'OK comments': $out"

  # 2. Drift manifest (comments pinned at pin1 changed in pin2) -> exit 3 + stat.
  m_drift="$tmp/drift.tsv"
  printf 'area\tswift files\totwarchive paths\tpinned commit\tnote\n' > "$m_drift"
  printf 'work-page\tA.swift\tapp/views/works/show.html.erb\t%s\tunchanged\n' "$pin1" >> "$m_drift"
  printf 'comments\tB.swift\tapp/views/comments/_comment_thread.html.erb\t%s\tdrifted\n' "$pin1" >> "$m_drift"

  set +e
  out="$(OTWARCHIVE_REPO_URL="$url" "$self" --cache "$cache" --manifest "$m_drift" 2>&1)"
  rc=$?
  set -e
  [ "$rc" -eq 3 ] || fail_test "drift run exited $rc (expected 3): $out"
  printf '%s\n' "$out" | grep -qx 'OK work-page' || fail_test "missing 'OK work-page' in drift run: $out"
  printf '%s\n' "$out" | grep -q "^DRIFT comments: 1 file changed since " || fail_test "missing DRIFT header: $out"
  printf '%s\n' "$out" | grep -q '_comment_thread.html.erb' || fail_test "missing diff --stat path: $out"

  # 3. --diff comments prints full unified diff -> exit 0.
  set +e
  out="$(OTWARCHIVE_REPO_URL="$url" "$self" --cache "$cache" --manifest "$m_drift" --diff comments 2>&1)"
  rc=$?
  set -e
  [ "$rc" -eq 0 ] || fail_test "--diff exited $rc (expected 0): $out"
  printf '%s\n' "$out" | grep -q -- '-<ol class="thread">v1</ol>' || fail_test "--diff missing old line: $out"
  printf '%s\n' "$out" | grep -q -- '+<ol class="thread">v2</ol>' || fail_test "--diff missing new line: $out"

  # 4. Bad manifest: unknown commit -> exit 2.
  m_bad_sha="$tmp/bad-sha.tsv"
  printf 'area\tswift files\totwarchive paths\tpinned commit\tnote\n' > "$m_bad_sha"
  printf 'comments\tB.swift\tapp/views/comments/_comment_thread.html.erb\tdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef\tbad\n' >> "$m_bad_sha"

  set +e
  out="$(OTWARCHIVE_REPO_URL="$url" "$self" --cache "$cache" --manifest "$m_bad_sha" 2>&1)"
  rc=$?
  set -e
  [ "$rc" -eq 2 ] || fail_test "unknown commit exited $rc (expected 2): $out"

  # 5. Bad manifest: path missing at pin -> exit 2.
  m_bad_path="$tmp/bad-path.tsv"
  printf 'area\tswift files\totwarchive paths\tpinned commit\tnote\n' > "$m_bad_path"
  printf 'comments\tB.swift\tapp/views/comments/does_not_exist.html.erb\t%s\tmissing\n' "$pin1" >> "$m_bad_path"

  set +e
  out="$(OTWARCHIVE_REPO_URL="$url" "$self" --cache "$cache" --manifest "$m_bad_path" 2>&1)"
  rc=$?
  set -e
  [ "$rc" -eq 2 ] || fail_test "missing path exited $rc (expected 2): $out"

  # 6. Bad --diff area -> exit 2.
  set +e
  out="$(OTWARCHIVE_REPO_URL="$url" "$self" --cache "$cache" --manifest "$m_drift" --diff no-such-area 2>&1)"
  rc=$?
  set -e
  [ "$rc" -eq 2 ] || fail_test "unknown --diff area exited $rc (expected 2): $out"

  echo "check-otwarchive-drift --self-test: OK"
  exit 0
}

if [ "$MODE" = "self-test" ]; then
  run_self_test
fi

case "$REPO_URL" in
  *archiveofourown.org*)
    echo "check-otwarchive-drift: refusing non-source URL ($REPO_URL); talk to github.com only" >&2
    exit 1
    ;;
esac

if [ ! -f "$MANIFEST" ]; then
  echo "check-otwarchive-drift: manifest not found: $MANIFEST" >&2
  exit 2
fi

ensure_cache() {
  if [ -d "$CACHE/.git" ]; then
    git -C "$CACHE" fetch --quiet --filter=blob:none origin master
  elif [ -e "$CACHE" ]; then
    echo "check-otwarchive-drift: cache path exists and is not a git repo: $CACHE" >&2
    exit 1
  else
    mkdir -p "$(dirname "$CACHE")"
    git clone --quiet --filter=blob:none --no-checkout --single-branch --branch master "$REPO_URL" "$CACHE"
  fi
  if ! git -C "$CACHE" rev-parse --verify --quiet origin/master >/dev/null 2>&1; then
    echo "check-otwarchive-drift: origin/master missing in cache $CACHE" >&2
    exit 1
  fi
}

is_hex_sha() {
  case "$1" in
    *[!0-9a-fA-F]*|"") return 1 ;;
  esac
  len="$(printf '%s' "$1" | wc -c | tr -d ' ')"
  [ "$len" -ge 7 ] && [ "$len" -le 40 ]
}

# Validate one manifest row's commit and every pinned path at that commit.
# Returns 0 if valid, 1 if bad (error printed to stderr).
validate_row() {
  v_line="$1"
  v_area="$2"
  v_paths="$3"
  v_pin="$4"

  if ! is_hex_sha "$v_pin"; then
    echo "check-otwarchive-drift: bad manifest line $v_line ($v_area): invalid commit pin '$v_pin'" >&2
    return 1
  fi
  if ! git -C "$CACHE" rev-parse --verify --quiet "${v_pin}^{commit}" >/dev/null 2>&1; then
    echo "check-otwarchive-drift: bad manifest line $v_line ($v_area): unknown commit '$v_pin'" >&2
    return 1
  fi

  v_bad=0
  set -f
  for v_p in $v_paths; do
    if [ -z "$(git -C "$CACHE" ls-tree "$v_pin" -- "$v_p" 2>/dev/null)" ]; then
      echo "check-otwarchive-drift: bad manifest line $v_line ($v_area): path missing at $v_pin: $v_p" >&2
      v_bad=1
    fi
  done
  set +f
  return "$v_bad"
}

ensure_cache

line_no=0
seen_areas=" "
bad_manifest=0
any_drift=0
diff_found=0
row_count=0

exec 3< "$MANIFEST"
while IFS="$TAB" read -r area swift_files otw_paths pin note extra <&3 || [ -n "${area:-}" ]; do
  line_no=$((line_no + 1))

  # Skip blank lines, comments, and the TSV header row.
  case "$area" in
    ""|"#"*) continue ;;
  esac
  if [ "$area" = "area" ] && [ "$pin" = "pinned commit" ]; then
    continue
  fi

  row_count=$((row_count + 1))

  if [ -z "$swift_files" ] || [ -z "$otw_paths" ] || [ -z "$pin" ] || [ -z "$note" ] || [ -n "${extra:-}" ]; then
    echo "check-otwarchive-drift: bad manifest line $line_no ($area): expected 5 non-empty tab-separated columns" >&2
    bad_manifest=1
    continue
  fi

  case "$seen_areas" in
    *" $area "*)
      echo "check-otwarchive-drift: bad manifest line $line_no: duplicate area '$area'" >&2
      bad_manifest=1
      continue
      ;;
  esac
  seen_areas="${seen_areas}${area} "

  if [ "$MODE" = "diff" ]; then
    if [ "$area" != "$DIFF_AREA" ]; then
      continue
    fi
    diff_found=1
    if ! validate_row "$line_no" "$area" "$otw_paths" "$pin"; then
      exec 3<&-
      exit 2
    fi
    set -f
    # shellcheck disable=SC2086
    git -C "$CACHE" --no-pager diff "$pin..origin/master" -- $otw_paths
    set +f
    exec 3<&-
    exit 0
  fi

  if ! validate_row "$line_no" "$area" "$otw_paths" "$pin"; then
    bad_manifest=1
    continue
  fi

  set -f
  # shellcheck disable=SC2086
  changed="$(git -C "$CACHE" diff --name-only "$pin..origin/master" -- $otw_paths)"
  set +f

  if [ -z "$changed" ]; then
    printf 'OK %s\n' "$area"
  else
    any_drift=1
    count="$(printf '%s\n' "$changed" | wc -l | tr -d ' ')"
    if [ "$count" -eq 1 ]; then
      unit="file"
    else
      unit="files"
    fi
    printf 'DRIFT %s: %s %s changed since %.8s\n' "$area" "$count" "$unit" "$pin"
    set -f
    # shellcheck disable=SC2086
    git -C "$CACHE" --no-pager diff --stat "$pin..origin/master" -- $otw_paths
    set +f
  fi
done
exec 3<&-

if [ "$MODE" = "diff" ]; then
  if [ "$diff_found" -eq 0 ]; then
    echo "check-otwarchive-drift: unknown area '$DIFF_AREA'" >&2
    exit 2
  fi
  exit 0
fi

if [ "$row_count" -eq 0 ]; then
  echo "check-otwarchive-drift: manifest has no rows: $MANIFEST" >&2
  exit 2
fi

if [ "$bad_manifest" -ne 0 ]; then
  exit 2
fi

if [ "$any_drift" -ne 0 ]; then
  exit 3
fi

exit 0
