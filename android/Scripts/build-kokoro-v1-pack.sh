#!/bin/sh
# Builds the Kokoro v1.0 English voice pack that Android's ONNX Runtime engine downloads from this
# repo's GitHub Releases (KOKORO-ENGINE). The Android counterpart of iOS's
# Scripts/pack-kokoro-ane-github-release.sh: every input is pinned by commit or release and by
# SHA-256, nothing comes from Hugging Face, and nothing here is eSpeak NG or its data.
#
#   kokoro-v1_0-onnx-en/
#     manifest.json              format, tag, voices, and every file's size and SHA-256
#     kokoro-v1.0.int8.onnx      Kokoro-82M v1.0, int8 (kokoro-onnx release model-files-v1.0)
#     vocab.json                 the model config's phoneme vocabulary
#     voices/<id>.bin            28 English voices, each a flat [510, 256] little-endian fp32 table
#     lexicon/us_gold.json       Misaki's American lexicons (hexgrad/misaki)
#     lexicon/us_silver.json
#     g2p/…                      only with KOKORO_G2P_DIR (see below)
#     licenses/…                 Apache-2.0 (Kokoro, Misaki), MIT (kokoro-onnx)
#
# Usage:
#   sh android/Scripts/build-kokoro-v1-pack.sh [out.zip]
# then (the owner's step, never run by an agent):
#   gh release create kokoro-v1_0-onnx-en-1 out.zip --repo cidy02/kudos-ao3-reader \
#     --title "Kokoro v1.0 voice pack (Android)" --notes "Kokoro v1.0 int8 ONNX, 28 English voices, Misaki lexicons."
# and set KokoroV1Pack.EXPECTED_SHA256 to the SHA-256 this script prints.
#
# The zip is built with Python's zipfile (fixed dates and modes, sorted entries, deflate level 9),
# so the same inputs give the same bytes with the same zlib. manifest.json's per-file SHA-256s
# are the content check that holds whatever the zlib; the app verifies both.
#
# KOKORO_G2P_DIR: an optional folder of out-of-vocabulary G2P model files (mini-bart-g2p ONNX and
# its tokenizer files). It is NOT fetched here: the model lives on Hugging Face, which this
# project does not download from, and its licence must be checked by a person first (see
# docs/android/parity-reviews/KOKORO-ENGINE.md). Its files are copied into g2p/ as they are.
set -eu

OUT="${1:-${TMPDIR:-/tmp}/kokoro-v1_0-onnx-en.zip}"
TAG="kokoro-v1_0-onnx-en-1"
ROOT_NAME="kokoro-v1_0-onnx-en"

MODEL_URL="https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/kokoro-v1.0.int8.onnx"
MODEL_SHA="6e742170d309016e5891a994e1ce1559c702a2ccd0075e67ef7157974f6406cb"
VOICES_URL="https://github.com/thewh1teagle/kokoro-onnx/releases/download/model-files-v1.0/voices-v1.0.bin"
VOICES_SHA="bca610b8308e8d99f32e6fe4197e7ec01679264efed0cac9140fe9c29f1fbf7d"

KOKORO_ONNX_COMMIT="3596b26764286a7de9d90c363e988d50578918e5"
MISAKI_COMMIT="fba1236595f2d2bf21d414ba6e57d25256afada3"
KOKORO_COMMIT="dfb907a02bba8152ca444717ca5d78747ccb4bec"
RAW="https://raw.githubusercontent.com"

WORKDIR="$(mktemp -d "${TMPDIR:-/tmp}/kokoro-v1-pack.XXXXXX")"
cleanup() { rm -rf "$WORKDIR"; }
trap cleanup EXIT
SRC="$WORKDIR/src"
PACK="$WORKDIR/pack/$ROOT_NAME"
mkdir -p "$SRC" "$PACK/voices" "$PACK/lexicon" "$PACK/licenses"

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

# fetch URL DEST SHA256
fetch() {
  echo "GET $1"
  curl -fsSL --retry 3 -o "$2" "$1"
  actual="$(sha256 "$2")"
  if [ "$actual" != "$3" ]; then
    echo "SHA-256 mismatch for $1: $actual (expected $3)" >&2
    exit 1
  fi
}

fetch "$MODEL_URL" "$SRC/kokoro-v1.0.int8.onnx" "$MODEL_SHA"
fetch "$VOICES_URL" "$SRC/voices-v1.0.bin" "$VOICES_SHA"
fetch "$RAW/thewh1teagle/kokoro-onnx/$KOKORO_ONNX_COMMIT/src/kokoro_onnx/config.json" "$SRC/config.json" \
  "5abb01e2403b072bf03d04fde160443e209d7a0dad49a423be15196b9b43c17f"
fetch "$RAW/thewh1teagle/kokoro-onnx/$KOKORO_ONNX_COMMIT/LICENSE" "$PACK/licenses/kokoro-onnx-MIT.txt" \
  "f61fdd0217de9ece8fa699912848d91187d84879fc2e689f0906d0c1299e955e"
fetch "$RAW/hexgrad/misaki/$MISAKI_COMMIT/misaki/data/us_gold.json" "$PACK/lexicon/us_gold.json" \
  "dc414872a49a28ae6c141463d502fd945f3b2fde040484fdc47d00cc4612686f"
fetch "$RAW/hexgrad/misaki/$MISAKI_COMMIT/misaki/data/us_silver.json" "$PACK/lexicon/us_silver.json" \
  "de8f67be911bb6c659187b4a65fd966b6a30e56350e0f790d763210b053ac475"
fetch "$RAW/hexgrad/misaki/$MISAKI_COMMIT/LICENSE" "$PACK/licenses/misaki-Apache-2.0.txt" \
  "c71d239df91726fc519c6eb72d318ec65820627232b2f796219e87dcf35d0ab4"
fetch "$RAW/hexgrad/kokoro/$KOKORO_COMMIT/LICENSE" "$PACK/licenses/kokoro-Apache-2.0.txt" \
  "c71d239df91726fc519c6eb72d318ec65820627232b2f796219e87dcf35d0ab4"

cp "$SRC/kokoro-v1.0.int8.onnx" "$PACK/kokoro-v1.0.int8.onnx"

if [ -n "${KOKORO_G2P_DIR:-}" ]; then
  mkdir -p "$PACK/g2p"
  cp -R "$KOKORO_G2P_DIR"/. "$PACK/g2p/"
  echo "copied G2P files from KOKORO_G2P_DIR"
fi

# vocab.json, the 28 voices, manifest.json and the zip. Standard library only; -I so nothing in
# the working directories is imported.
python3 -I - "$SRC" "$PACK" "$OUT" "$TAG" "$ROOT_NAME" \
  "$KOKORO_ONNX_COMMIT" "$MISAKI_COMMIT" "$KOKORO_COMMIT" <<'PYEOF'
import ast, hashlib, json, os, sys, zipfile

src, pack, out, tag, root_name, kokoro_onnx_commit, misaki_commit, kokoro_commit = sys.argv[1:9]

# Same 28 voices as iOS's Core ML pack (Scripts/pack-kokoro-ane-github-release.sh).
VOICES = """af_alloy af_aoede af_bella af_heart af_jessica af_kore af_nicole af_nova af_river
af_sarah af_sky am_adam am_echo am_eric am_fenrir am_liam am_michael am_onyx am_puck am_santa
bf_alice bf_emma bf_isabella bf_lily bm_daniel bm_fable bm_george bm_lewis""".split()
ROWS, COLS = 510, 256

with open(os.path.join(src, "config.json"), encoding="utf-8") as fp:
    vocab = json.load(fp)["vocab"]
with open(os.path.join(pack, "vocab.json"), "w", encoding="utf-8") as fp:
    json.dump(vocab, fp, ensure_ascii=False, sort_keys=True, separators=(",", ":"))

# voices-v1.0.bin is a NumPy .npz: a zip of <voice>.npy, each a (510, 1, 256) '<f4' array.
with zipfile.ZipFile(os.path.join(src, "voices-v1.0.bin")) as npz:
    for voice in VOICES:
        raw = npz.read(voice + ".npy")
        if raw[:6] != b"\x93NUMPY":
            raise SystemExit(f"{voice}: not a .npy array")
        major = raw[6]
        header_len = int.from_bytes(raw[8:10] if major == 1 else raw[8:12], "little")
        start = (10 if major == 1 else 12) + header_len
        header = ast.literal_eval(raw[10 if major == 1 else 12:start].decode("latin1"))
        if header["descr"] != "<f4" or header["fortran_order"] or header["shape"] != (ROWS, 1, COLS):
            raise SystemExit(f"{voice}: unexpected array {header}")
        payload = raw[start:]
        if len(payload) != ROWS * COLS * 4:
            raise SystemExit(f"{voice}: {len(payload)} bytes")
        with open(os.path.join(pack, "voices", voice + ".bin"), "wb") as fp:
            fp.write(payload)
print(f"packed {len(VOICES)} English voices")

def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as fp:
        for chunk in iter(lambda: fp.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()

files = {}
for base, _, names in os.walk(pack):
    for name in names:
        path = os.path.join(base, name)
        rel = os.path.relpath(path, pack).replace(os.sep, "/")
        files[rel] = {"bytes": os.path.getsize(path), "sha256": sha256(path)}

manifest = {
    "format": 1,
    "tag": tag,
    "model": "kokoro-v1.0.int8.onnx",
    "vocab": "vocab.json",
    "sampleRate": 24000,
    "voices": VOICES,
    "lexicons": ["lexicon/us_gold.json", "lexicon/us_silver.json"],
    "g2p": sorted(k for k in files if k.startswith("g2p/")),
    "files": dict(sorted(files.items())),
    "sources": {
        "model": "github.com/thewh1teagle/kokoro-onnx release model-files-v1.0 kokoro-v1.0.int8.onnx",
        "voices": "github.com/thewh1teagle/kokoro-onnx release model-files-v1.0 voices-v1.0.bin",
        "vocab": f"github.com/thewh1teagle/kokoro-onnx@{kokoro_onnx_commit} src/kokoro_onnx/config.json",
        "lexicons": f"github.com/hexgrad/misaki@{misaki_commit} misaki/data",
        "kokoroLicense": f"github.com/hexgrad/kokoro@{kokoro_commit} LICENSE",
    },
    "licenses": {
        "kokoro-v1.0.int8.onnx": "Apache-2.0 (Kokoro-82M weights, hexgrad)",
        "voices": "Apache-2.0 (Kokoro-82M voices, hexgrad)",
        "vocab.json": "Apache-2.0 (Kokoro-82M config)",
        "lexicon": "Apache-2.0 (Misaki, hexgrad)",
        "conversion": "MIT (kokoro-onnx, thewh1teagle)",
    },
}
manifest_path = os.path.join(pack, "manifest.json")
with open(manifest_path, "w", encoding="utf-8") as fp:
    json.dump(manifest, fp, ensure_ascii=False, indent=2, sort_keys=False)
    fp.write("\n")

entries = sorted(list(files) + ["manifest.json"])
with zipfile.ZipFile(out, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
    for rel in entries:
        info = zipfile.ZipInfo(f"{root_name}/{rel}", date_time=(1980, 1, 1, 0, 0, 0))
        info.compress_type = zipfile.ZIP_DEFLATED
        info.create_system = 3
        info.external_attr = 0o100644 << 16
        with open(os.path.join(pack, rel), "rb") as fp:
            zf.writestr(info, fp.read(), compress_type=zipfile.ZIP_DEFLATED, compresslevel=9)
print(f"{len(entries)} files in {root_name}/")
PYEOF

echo "zip:    $OUT"
echo "bytes:  $(wc -c < "$OUT" | tr -d ' ')"
echo "sha256: $(sha256 "$OUT")"
echo "Owner step: upload as release $TAG, then set KokoroV1Pack.EXPECTED_SHA256 and EXPECTED_BYTES."
