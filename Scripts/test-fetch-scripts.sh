#!/bin/sh
# Offline tests for the fetch and pack scripts, with fake git and curl on PATH (no network, no Xcode):
#   fetch-fluidaudio.sh  stamps each install; a stale, missing or hand-made tree is refused, not silently kept.
#   fetch-pdfium.sh      PDFIUM_WORK_DIR is only a parent folder; a failed run never deletes anything in it.
#   pack-kokoro-onnx-github-release.sh  reads the pinned Int8 pack SHA-256 and size from the app.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d "${TMPDIR:-/tmp}/kudos-fetch-test.XXXXXX")"
trap 'rm -rf "$T"' EXIT
FAILS=0
fail() { echo "FAIL: $*" >&2; FAILS=$((FAILS + 1)); }

mkdir -p "$T/bin" "$T/repo/Scripts"
cp "$ROOT/Scripts/fetch-fluidaudio.sh" "$ROOT/Scripts/fluidaudio-kudos.patch" "$ROOT/Scripts/fetch-pdfium.sh" \
  "$T/repo/Scripts/"
COMMIT="$(sed -n 's/^COMMIT="\(.*\)"$/\1/p' "$ROOT/Scripts/fetch-fluidaudio.sh")"

# Fake git: a clone makes a tree that still has LuxTTS; apply adds the frontend unless NO_FRONTEND is set.
cat > "$T/bin/git" <<FAKE
#!/bin/sh
case "\$*" in
  *clone*) for d; do :; done
           mkdir -p "\$d/.git" "\$d/Sources/FluidAudio/TTS/LuxTts" "\$d/Sources/FluidAudio/TTS/KokoroAne/G2P/English" ;;
  *rev-parse*) echo "$COMMIT" ;;
  *apply*) [ -n "\${NO_FRONTEND:-}" ] || \
           touch "\$2/Sources/FluidAudio/TTS/KokoroAne/G2P/English/KokoroAneEnglishTextFrontend.swift" ;;
esac
exit 0
FAKE
# Fake curl: every download fails the way a 404 does.
printf '#!/bin/sh\nexit 22\n' > "$T/bin/curl"
chmod +x "$T/bin/git" "$T/bin/curl"
PATH="$T/bin:$PATH"; export PATH

cd "$T/repo"
FA=Scripts/fetch-fluidaudio.sh
expect() {  # expect <exit code> <label> <command...>
  want=$1; label=$2; shift 2
  set +e; "$@" >/dev/null 2>&1; got=$?; set -e
  [ "$got" = "$want" ] || fail "$label: exit $got, expected $want"
}

expect 1 "check before any fetch" $FA --check
expect 0 "first fetch" $FA
[ -f Packages/FluidAudio/.kudos-fetch-stamp ] || fail "first fetch wrote no stamp"
[ ! -e Packages/FluidAudio/Sources/FluidAudio/TTS/LuxTts ] || fail "first fetch kept LuxTTS"
expect 0 "check after fetch" $FA --check
expect 0 "re-run on an up-to-date tree" $FA
echo "# changed" >> Scripts/fluidaudio-kudos.patch
expect 1 "re-run after the patch changed" $FA
expect 1 "check after the patch changed" $FA --check
expect 0 "forced re-fetch" $FA --force
expect 0 "check after forced re-fetch" $FA --check
rm -f Packages/FluidAudio/.kudos-fetch-stamp
expect 1 "re-run on a tree with no stamp" $FA
expect 0 "forced re-fetch" $FA --force
mkdir Packages/FluidAudio/Sources/FluidAudio/TTS/LuxTts
expect 1 "check on a tree that has LuxTTS" $FA --check
expect 0 "forced re-fetch" $FA --force
rm Packages/FluidAudio/Sources/FluidAudio/TTS/KokoroAne/G2P/English/KokoroAneEnglishTextFrontend.swift
expect 1 "check on a tree without the frontend" $FA --check
rm -rf Packages
NO_FRONTEND=1; export NO_FRONTEND
expect 1 "fetch where the patch adds no frontend" $FA
unset NO_FRONTEND
[ ! -e Packages/FluidAudio ] || fail "a failed fetch left Packages/FluidAudio behind"
expect 2 "unknown option" $FA --bogus

mkdir -p "$T/parent"
echo keep > "$T/parent/precious"
set +e
PDFIUM_WORK_DIR="$T/parent" LIPO=true INSTALL_NAME_TOOL=true sh Scripts/fetch-pdfium.sh --force >/dev/null 2>&1
got=$?
set -e
[ "$got" != 0 ] || fail "fetch-pdfium succeeded although every download failed"
[ -f "$T/parent/precious" ] || fail "fetch-pdfium deleted a file in PDFIUM_WORK_DIR"
[ -z "$(ls "$T/parent" | grep fetch-pdfium || true)" ] || fail "fetch-pdfium left its work folder behind"

PINNED="$(sh "$ROOT/Scripts/pack-kokoro-onnx-github-release.sh" --expected)" || fail "pack script cannot read the pins"
echo "$PINNED" | grep -Eq '^[0-9a-f]{64} [0-9]+$' || fail "pack script read odd pins: $PINNED"
CONFIG="$ROOT/kudos-ao3-reader/Features/ReaderReadium/KokoroModelConfiguration.swift"
grep -q "\"${PINNED%% *}\"" "$CONFIG" || fail "pinned SHA-256 ${PINNED%% *} is not the one in the app"

if [ "$FAILS" -ne 0 ]; then
  echo "test-fetch-scripts: $FAILS failure(s)" >&2
  exit 1
fi
echo "test-fetch-scripts: all passed"
