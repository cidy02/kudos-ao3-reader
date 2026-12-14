#!/bin/sh
# Build the Kokoro v1.0 ONNX voice pack that Kudos downloads on iOS 26.x
# (the `OnnxKokoroTTSService` engine). No eSpeak, no GPL code or data.
#
# Layout (one top-level folder, every entry STORED, fixed timestamps, sorted):
#
#   kokoro-onnx-v1_0/kokoro-v1.0.int8.onnx      Kokoro-82M v1.0, int8 ONNX export
#   kokoro-onnx-v1_0/vocab.json                 Kokoro token table (114 symbols)
#   kokoro-onnx-v1_0/voices/<28 voices>.bin     raw [510, 256] fp32 style vectors
#   kokoro-onnx-v1_0/us_lexicon_cache.json      Misaki US lexicon (FluidAudio cache form)
#   kokoro-onnx-v1_0/g2p_vocab.json             BART G2P vocabulary
#   kokoro-onnx-v1_0/G2PEncoder.mlmodelc/…      BART G2P encoder (Core ML)
#   kokoro-onnx-v1_0/G2PDecoder.mlmodelc/…      BART G2P decoder (Core ML)
#   kokoro-onnx-v1_0/NOTICE.txt                 sources and licences
#   kokoro-onnx-v1_0/LICENSE-Apache-2.0.txt     Apache License 2.0 text
#
# Every input is GitHub-hosted and SHA-256-pinned; nothing comes from Hugging
# Face:
#   * thewh1teagle/kokoro-onnx release `model-files-v1.0` (repo MIT; its README
#     states "kokoro model: Apache 2.0"): kokoro-v1.0.int8.onnx, voices-v1.0.bin.
#   * this repo's own release `kokoro-ane-coreml-fp16-2` (the Core ML pack,
#     already pinned in KokoroGitHubPack.swift): vocab.json, G2P, lexicon.
#     Those files come from FluidInference/kokoro-82m-coreml (Apache-2.0).
#
# The zip is deterministic (stored entries, 1980-01-01 timestamps, sorted
# names), so the SHA-256 printed at the end is the same on any machine and
# must equal `KokoroModelPack.int8V10.expectedArchiveSHA256`. If it does not,
# an input changed: stop and investigate before uploading anything.
#
# Usage:
#   Scripts/pack-kokoro-onnx-github-release.sh [/tmp/kokoro-onnx-v1_0-int8.zip]
#   gh release create kokoro-onnx-v1_0-1 /tmp/kokoro-onnx-v1_0-int8.zip \
#     --repo cidy02/kudos-ao3-reader --title "Kokoro v1.0 ONNX voice pack" \
#     --notes "Kokoro-82M v1.0 (Apache-2.0) int8 ONNX + Misaki lexicon + BART G2P for Kudos TTS on iOS 26."
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:-${TMPDIR:-/tmp}/kokoro-onnx-v1_0-int8.zip}"
WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/kokoro-onnx-pack.XXXXXX")"
cleanup() { rm -rf "$WORKDIR"; }
trap cleanup EXIT

ONNX_RELEASE="https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0"
ANE_RELEASE="https://github.com/cidy02/kudos-ao3-reader/releases/download/kokoro-ane-coreml-fp16-2"

fetch() {
  url="$1"; dest="$2"; sha="$3"
  echo "GET $url"
  curl -fsSL --retry 3 -o "$dest" "$url"
  actual="$(shasum -a 256 "$dest" 2>/dev/null || sha256sum "$dest")"
  actual="${actual%% *}"
  if [ "$actual" != "$sha" ]; then
    echo "SHA-256 mismatch for $url: got $actual, want $sha" >&2
    exit 1
  fi
}

fetch "$ONNX_RELEASE/kokoro-v1.0.int8.onnx" "$WORKDIR/kokoro-v1.0.int8.onnx" \
  6e742170d309016e5891a994e1ce1559c702a2ccd0075e67ef7157974f6406cb
fetch "$ONNX_RELEASE/voices-v1.0.bin" "$WORKDIR/voices-v1.0.bin" \
  bca610b8308e8d99f32e6fe4197e7ec01679264efed0cac9140fe9c29f1fbf7d
fetch "$ANE_RELEASE/kokoro-ane-coreml-fp16.zip" "$WORKDIR/ane.zip" \
  c8d747b749e66ae4ef6d94f2e7c6028d4ce6aa11e6fd7acc937287404a08fdb4
# The Apache-2.0 text shipped beside the Apache-2.0 files (from the FluidAudio
# commit Scripts/fetch-fluidaudio.sh pins).
fetch "https://raw.githubusercontent.com/FluidInference/FluidAudio/4dbf4f9f9a5ff3a53ade848d7ba4e3df13db859b/LICENSE" \
  "$WORKDIR/LICENSE-Apache-2.0.txt" \
  c71d239df91726fc519c6eb72d318ec65820627232b2f796219e87dcf35d0ab4

python3 -I "$ROOT/Scripts/pack-kokoro-onnx-github-release.py" "$WORKDIR" "$OUT"

shasum -a 256 "$OUT" 2>/dev/null || sha256sum "$OUT"
ls -l "$OUT"
