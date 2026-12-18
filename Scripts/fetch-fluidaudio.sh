#!/bin/sh
# Materialise Packages/FluidAudio — the patched FluidAudio both Kokoro TTS
# engines build against (Core ML synthesis, and the English text frontend the
# ONNX Runtime engine uses).
#
# `Packages/` is gitignored, exactly like `Vendor/` (PDFium): a 6.4 MB third-party source tree does not belong in this repo's
# history, and a fork pinned by revision plus a reviewable patch is both
# smaller and easier to re-apply when upstream moves.
#
# Upstream is Apache-2.0 (see Packages/FluidAudio/LICENSE after running this,
# and kudos-ao3-reader/Legal/ThirdPartyNotices.txt), which is one-way
# compatible with this project's AGPL-3.0.
#
# Usage:  Scripts/fetch-fluidaudio.sh [--force | --check]
#
# Every install is stamped (Packages/FluidAudio/.kudos-fetch-stamp) with the
# pinned upstream commit and a SHA-256 of this script plus the patch. A
# re-run without --force exits 0 only when that stamp still matches and the
# tree looks patched; a stale or missing stamp is an error that says to re-run
# with --force, so a changed patch can never be skipped silently. `--check`
# runs only that verification (build-unsigned-ipa.sh and verify.sh call it).
set -eu

REPO="https://github.com/FluidInference/FluidAudio.git"
# Pinned exactly: v0.15.6. Bump both together, then re-run with --force and
# re-verify the patch still applies.
COMMIT="4dbf4f9f9a5ff3a53ade848d7ba4e3df13db859b"
VERSION="0.15.6"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/Packages/FluidAudio"
PATCH="$ROOT/Scripts/fluidaudio-kudos.patch"

STAMP="$DEST/.kudos-fetch-stamp"
FRONTEND="Sources/FluidAudio/TTS/KokoroAne/G2P/English/KokoroAneEnglishTextFrontend.swift"

[ -f "$PATCH" ] || { echo "missing $PATCH" >&2; exit 1; }

sha256_of() {
  if command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$@" | awk '{print $1}'
  else
    sha256sum "$@" | awk '{print $1}'
  fi
}

# The recipe is this script plus the patch: change either and every existing
# install becomes stale.
RECIPE="$(cat "$0" "$PATCH" | sha256_of)"
EXPECTED_STAMP="commit=$COMMIT
recipe=$RECIPE"

# Prints why the tree at $DEST is not the one this recipe makes; prints
# nothing when it is.
install_problem() {
  if [ ! -d "$DEST" ]; then
    echo "Packages/FluidAudio is missing"
  elif [ ! -f "$STAMP" ]; then
    echo "Packages/FluidAudio has no fetch stamp (made by an older fetch script, or by hand)"
  elif [ "$(cat "$STAMP")" != "$EXPECTED_STAMP" ]; then
    echo "Packages/FluidAudio was made from a different commit, script or patch"
  elif [ ! -f "$DEST/$FRONTEND" ]; then
    echo "Packages/FluidAudio lacks the patched KokoroAneEnglishTextFrontend"
  elif [ -e "$DEST/Sources/FluidAudio/TTS/LuxTts" ]; then
    echo "Packages/FluidAudio still contains LuxTTS"
  fi
}

case "${1:-}" in
  --check)
    PROBLEM="$(install_problem)"
    if [ -n "$PROBLEM" ]; then
      echo "fetch-fluidaudio: $PROBLEM." >&2
      echo "                  Fix it with:  Scripts/fetch-fluidaudio.sh --force" >&2
      exit 1
    fi
    exit 0
    ;;
  --force)
    rm -rf "$DEST"
    ;;
  "")
    if [ -e "$DEST" ]; then
      PROBLEM="$(install_problem)"
      if [ -z "$PROBLEM" ]; then
        echo "Packages/FluidAudio is already up to date."
        exit 0
      fi
      echo "fetch-fluidaudio: $PROBLEM." >&2
      echo "                  Re-run with --force to replace it." >&2
      exit 1
    fi
    ;;
  *)
    echo "usage: Scripts/fetch-fluidaudio.sh [--force | --check]" >&2
    exit 2
    ;;
esac

WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/fluidaudio.XXXXXX")"
cleanup() { rm -rf "$WORKDIR"; }
trap cleanup EXIT

echo "Cloning FluidAudio $VERSION ($COMMIT)…"
git clone -q --filter=blob:none "$REPO" "$WORKDIR/FluidAudio"
git -C "$WORKDIR/FluidAudio" checkout -q "$COMMIT"

ACTUAL="$(git -C "$WORKDIR/FluidAudio" rev-parse HEAD)"
if [ "$ACTUAL" != "$COMMIT" ]; then
  echo "commit mismatch: wanted $COMMIT, got $ACTUAL" >&2
  exit 1
fi
rm -rf "$WORKDIR/FluidAudio/.git"

# Kudos links the FluidAudio library only. The CLI executable and the upstream
# test target are dropped (the Package.swift hunk in the patch removes their
# declarations, so their sources must go too), along with the benchmark note
# the upstream manifest `exclude:`s.
rm -rf "$WORKDIR/FluidAudio/Sources/FluidAudioCLI"
rm -rf "$WORKDIR/FluidAudio/Tests"
rm -f  "$WORKDIR/FluidAudio/Sources/FluidAudio/ASR/Parakeet/Unified/benchmark.md"
rm -f  "$WORKDIR/FluidAudio/Sources/FastClusterWrapper/README.md"
# LuxTTS is removed whole. Its G2P lexicon was harvested from espeak-ng
# output, and its G2P code describes itself as reproducing espeak's
# clause-level behaviour. Kudos never runs LuxTTS, so none of it is compiled
# or shipped: the engine folder and its upstream doc go here, and the patch
# drops the resource rule and every remaining reference (the `Repo.luxtts`
# and `TtsBackend.luxtts` cases, `ModelNames.LuxTts`, and their switch arms).
rm -rf "$WORKDIR/FluidAudio/Sources/FluidAudio/TTS/LuxTts"
rm -f  "$WORKDIR/FluidAudio/Documentation/TTS/LuxTts.md"

echo "Applying Scripts/fluidaudio-kudos.patch…"
git -C "$WORKDIR/FluidAudio" apply --verbose "$PATCH"

[ -f "$WORKDIR/FluidAudio/$FRONTEND" ] || { echo "patch did not add $FRONTEND" >&2; exit 1; }
[ ! -e "$WORKDIR/FluidAudio/Sources/FluidAudio/TTS/LuxTts" ] || { echo "LuxTTS was not removed" >&2; exit 1; }

mkdir -p "$ROOT/Packages"
mv "$WORKDIR/FluidAudio" "$DEST"

cat > "$DEST/KUDOS_PATCHES.md" <<EOF
# Kudos patches on FluidAudio $VERSION

Generated by \`Scripts/fetch-fluidaudio.sh\` — **do not edit this tree by
hand.** Change \`Scripts/fluidaudio-kudos.patch\` instead and re-run with
\`--force\`, so the divergence stays reviewable and re-appliable.

Pinned at upstream commit \`$COMMIT\`.

1. **Package.swift** — drop the \`fluidaudiocli\` executable product, the
   \`FluidAudioCLI\` target, and the upstream test target. Kudos links the
   library only; building a CLI into an iOS app target is pointless and the
   test target drags in resources the app does not ship. The library target
   also loses its resource rule: the only bundled resource was LuxTTS's G2P
   lexicon, harvested from espeak-ng output.
1a. **No LuxTTS** (\`ModelNames.swift\`, \`TtsBackend.swift\`) — the fetch
   script deletes \`Sources/FluidAudio/TTS/LuxTts\` whole (its G2P was
   built to reproduce espeak-ng's behaviour; Kudos never uses LuxTTS). The
   patch removes \`Repo.luxtts\`, \`TtsBackend.luxtts\` and
   \`ModelNames.LuxTts\`, and their arms in \`Repo.name\` and
   \`ModelNames.getRequiredModelNames\`, so nothing left refers to it.
2. **G2P** (\`G2PModel.swift\`) — load encoder/decoder \`.cpuAndGPU\` instead
   of \`.cpuOnly\`. \`cpuOnly\` *is* BNNS, and fanfic OOV words run a 64-step
   BART decode with a new shape every step.
3. **Seven-stage load** (\`KokoroAneModelStore.swift\`) — \`reshapeFrequency =
   .infrequent\` and \`specializationStrategy = .fastPrediction\`, so flexible
   \`[1, T]\` inputs do not rebuild a graph per utterance length.
4. **Seven-stage predict** (\`KokoroAneSynthesizer.swift\`) — synchronous
   \`MLModel.prediction(from:)\` instead of \`await\`. The async API hops to
   \`com.apple.e5rt.concurrentExecutionQueue\`, the faulting queue in every
   Kudos crash log.
5. **English frontend** (\`KokoroAneEnglishPhonemizer.swift\`) — after a
   complete lexicon miss and before letter-name initialisms, try apostrophe
   reinsertion (\`dont\` → \`don't\`) and de-elongation (\`yesss\` → \`yes\`).
   \`cant\` / \`beer\` never reach these because they hit the lexicon first.
6. **English \`the\`/\`to\` sandhi** (\`KokoroAneEnglishPhonemizer.swift\`) —
   after every word is resolved, rewrite \`the\`/\`The\` and \`to\`/\`To\`
   from the following phoneme (Misaki \`future_vowel\`). The bundled lexicon
   stores only the strong form (\`ði\`, \`tu\`), so "the book" otherwise
   says "thee book" — 105,383 + 67,403 corpus hits, about 7% of every
   word. All-caps \`THE\`/\`TO\` are left alone (POS-gated in Misaki).
7. **English inflection stemmers** (\`KokoroAneEnglishPhonemizer.swift\`) —
   after a complete lexicon miss, try Misaki \`stem_s\` / \`stem_ed\` /
   \`stem_ing\` in that order and append the US allomorph. Possessive
   \`X's\` is the \`"'s"\` branch of \`stem_s\`, not a special case.
   Gated on the stem already being known: G2P on the whole token
   already applies the suffix. \`James'\` (apostrophe, no \`s\`) is
   out of scope. The downloaded lexicon has patchy regular-inflection
   coverage; measured over 2.44M corpus words the three stemmers
   recover 49,457 of 113,827 G2P fallbacks (43.4%).
8. **Standalone English frontend** (new file
   \`KokoroAneEnglishTextFrontend.swift\`) — a public actor that runs the
   same text → Misaki IPA path as \`KokoroAneManager.phonemes(for:)\`
   (normaliser, lexicon, custom lexicon, BART G2P fallback) from a
   \`vocab.json\` and a lexicon folder alone, without loading the seven
   Core ML stages. Kudos's ONNX Runtime Kokoro engine (iOS 26) uses it, and
   can switch the BART G2P fallback off after a crash. It also adds
   \`setNeuralFallbackBracket(begin:end:)\`, so Kudos can mark just the
   G2P model load and each per-word G2P call as a crash-risk region. It
   checks for task cancellation before each word goes to G2P, reports a
   word to the observer only when it is actually sent to G2P, and turns a
   G2P failure on one word (anything but cancellation) into a logged skip of
   that word instead of an error that drops the whole sentence.

Patches 2–4 exist to route around the iOS 26.x libBNNS \`SIGSEGV\`
(FluidAudio #817 / #844). Kudos additionally does not run the Core ML engine
at all on iOS 26 — see \`KokoroAnePlayback\`. Patch 5 is a fanfic-frontend
recovery; patch 6 is the Misaki \`the\`/\`to\` weak-form post-pass; patch 7
is regular-inflection derivation; patch 8 exposes existing pieces and adds the G2P bracket hook.
None of 5–8 change compute-unit routing.
EOF

# Written last, so an interrupted run leaves no stamp and the next run refuses
# the half-made tree.
printf '%s\n' "$EXPECTED_STAMP" > "$STAMP"

echo "FluidAudio $VERSION ready at Packages/FluidAudio"
