#!/bin/sh
# Mechanical scar-tissue gates for the Android product line (Apple verify step 1 analogue).
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/app/src/main/java"

fail() {
  echo "INVARIANT FAIL: $*" >&2
  exit 1
}

echo "check-invariants: scanning $SRC"

# 1) User-Agent only defined in AO3UserAgent
ua_file="$SRC/io/github/cidy02/kudos/network/ao3/AO3UserAgent.kt"
ua_hits=$(grep -RIn --include='*.kt' 'Mozilla/5.0' "$SRC" | grep -v 'AO3UserAgent.kt' || true)
if [ -n "$ua_hits" ]; then
  echo "$ua_hits"
  fail "Mozilla/5.0 appears outside AO3UserAgent.kt"
fi
grep -q 'KudosReader/' "$ua_file" || \
  fail "AO3UserAgent must include KudosReader/<version> token"

# UA version token must track gradle versionName (via BuildConfig), not a
# hardcoded literal — a literal is exactly how this drifted to 0.1.0 while
# versionName moved to 0.2.0 and the old check still passed.
grep -q 'BuildConfig.VERSION_NAME' "$ua_file" || \
  fail "AO3UserAgent must derive version from BuildConfig.VERSION_NAME"
if grep -E 'APP_VERSION[[:space:]]*[:=][[:space:]]*"[0-9]+\.[0-9]' "$ua_file" >/dev/null 2>&1; then
  fail "AO3UserAgent.APP_VERSION must not be a hardcoded version string"
fi
gradle_version=$(sed -n 's/.*versionName[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' \
  "$ROOT/app/build.gradle.kts" | head -n 1)
if [ -z "$gradle_version" ]; then
  fail "app/build.gradle.kts must define versionName"
fi
# BuildConfig is generated from versionName; requiring BuildConfig.VERSION_NAME
# above means the UA token and versionName always agree. Echo for operators.
echo "check-invariants: UA version tracks BuildConfig.VERSION_NAME (gradle versionName=$gradle_version)"

# 2) Backup must never touch credentials.
# Comment lines are allowed (they document *why* passwords aren't stored);
# any real code reference is a failure. The previous version of this check
# could never fail: its `then` branch was a no-op, and its own filter stripped
# every line the first grep matched.
# Allowed: comment lines, and UI copy that promises passwords are NOT stored.
pw_hits=$(grep -RIn --include='*.kt' -iE 'password' \
  "$SRC/io/github/cidy02/kudos/backup" \
  | grep -vE ':[0-9]+: *(//|\*|/\*)' \
  | grep -viE 'never (stored|saved|written|included)' || true)
if [ -n "$pw_hits" ]; then
  echo "$pw_hits"
  fail "backup package must not reference passwords in code"
fi

# 3) Backup must not touch session/cookie stores
if grep -RIn --include='*.kt' -E 'CookieStore|sessionStore|AO3Session' \
  "$SRC/io/github/cidy02/kudos/backup" | grep -v BackupScreen >/dev/null 2>&1; then
  fail "backup package must not reference AO3 session/cookie stores"
fi

# 4) Backup version ceiling matches Apple current (v8)
grep -q 'const val CURRENT = 8' "$SRC/io/github/cidy02/kudos/backup/BackupVersion.kt" || \
  fail "BackupVersion.CURRENT must be 8 (Apple manifest currentVersion)"

# 5) Politeness default 600ms
grep -q 'minDelayBetweenRequestsMillis: Long = 600' \
  "$SRC/io/github/cidy02/kudos/network/ao3/AO3NetworkConfig.kt" || \
  fail "AO3NetworkConfig default pace must be 600ms"

# 6) Bundled legal texts (iOS check-invariants rule 9's Android half). About's Licence page shows
#    res/raw/license.txt, which must stay the repository LICENSE byte for byte; the third-party
#    notices must exist and name every vendored binary the build links. ThirdPartyNoticesTest
#    checks the Maven dependencies and their pinned versions.
RAW="$ROOT/app/src/main/res/raw"
[ -f "$RAW/license.txt" ] || fail "app/src/main/res/raw/license.txt (About › Licence) is missing"
if [ -f "$ROOT/../LICENSE" ] && ! cmp -s "$ROOT/../LICENSE" "$RAW/license.txt"; then
  fail "app/src/main/res/raw/license.txt has drifted from the repository LICENSE; copy it again"
fi
[ -f "$RAW/third_party_notices.txt" ] || fail "app/src/main/res/raw/third_party_notices.txt is missing"
for aar in $(sed -n 's/.*files("libs\/\([^"]*\)").*/\1/p' "$ROOT/app/build.gradle.kts"); do
  grep -q "Vendored: android/app/libs/$aar\$" "$RAW/third_party_notices.txt" || \
    fail "vendored $aar has no entry in third_party_notices.txt"
done

# 7) The Rich Text editor page (WRITE-3). The copyEditorCoreBundle Gradle task packages editor-core's committed
#    bundle (kudos-ao3-reader/Resources/EditorCore/, written by editor-core's `npm run bundle`) and editor-core/NOTICE
#    as assets/editor/; About shows both notices. RichEditorAssetsTest checks versions and the notices entry.
EDITOR_BUNDLE="$ROOT/../kudos-ao3-reader/Resources/EditorCore"
for f in editor.html editor.css editor.js THIRD-PARTY-NOTICES.txt; do
  [ -s "$EDITOR_BUNDLE/$f" ] || fail "editor-core bundle file $f is missing; run npm run bundle in editor-core/"
done
[ -s "$ROOT/../editor-core/NOTICE" ] || fail "editor-core/NOTICE (shown in About) is missing"
grep -q '^   Bundled: ' "$RAW/third_party_notices.txt" || \
  fail "third_party_notices.txt has no Bundled: lines for the editor bundle"

echo "check-invariants: OK"
