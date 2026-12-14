"""Assemble the deterministic Kokoro v1.0 ONNX pack zip.

Called by Scripts/pack-kokoro-onnx-github-release.sh, which downloads and
SHA-256-checks every input into WORKDIR first. Python stdlib only.

    python3 -I pack-kokoro-onnx-github-release.py WORKDIR OUT.zip
"""

import io
import os
import sys
import zipfile

TOP = "kokoro-onnx-v1_0"

# American (a*) and British (b*) English only: the frontend is English, so the
# other locales' voices would read English text with an accent at best.
VOICES = (
    "af_alloy af_aoede af_bella af_heart af_jessica af_kore af_nicole af_nova "
    "af_river af_sarah af_sky am_adam am_echo am_eric am_fenrir am_liam "
    "am_michael am_onyx am_puck am_santa bf_alice bf_emma bf_isabella bf_lily "
    "bm_daniel bm_fable bm_george bm_lewis"
).split()

VOICE_BYTES = 510 * 256 * 4

# Copied byte for byte from the Core ML pack (kokoro-ane-coreml-fp16-2).
ANE_FILES = {
    "kokoro-82m-coreml/ANE/vocab.json": "vocab.json",
    "kokoro-82m-coreml/us_lexicon_cache.json": "us_lexicon_cache.json",
    "kokoro-82m-coreml/g2p_vocab.json": "g2p_vocab.json",
}
ANE_DIRS = ("G2PEncoder.mlmodelc", "G2PDecoder.mlmodelc")

NOTICE = """Kokoro v1.0 ONNX voice pack for Kudos (iOS 26 Read Aloud)
=========================================================

Built by Scripts/pack-kokoro-onnx-github-release.sh in
https://github.com/cidy02/kudos-ao3-reader. Contains no eSpeak / espeak-ng
code or data.

kokoro-v1.0.int8.onnx, voices/*.bin
  Kokoro-82M v1.0 by hexgrad (https://github.com/hexgrad/kokoro), Apache
  License 2.0. ONNX export and voices file from the thewh1teagle/kokoro-onnx
  GitHub release "model-files-v1.0" (that repository is MIT; its README
  states "kokoro model: Apache 2.0"). voices/*.bin are the 28 English
  entries of voices-v1.0.bin, each a raw little-endian float32 [510, 256]
  array (the .npy payload without its header). Unmodified otherwise.

vocab.json
  The "vocab" table of Kokoro-82M's config (Apache License 2.0).

us_lexicon_cache.json, g2p_vocab.json, G2PEncoder.mlmodelc, G2PDecoder.mlmodelc
  From FluidInference/kokoro-82m-coreml (Apache License 2.0), as mirrored in
  this repository's release "kokoro-ane-coreml-fp16-2". The lexicon is
  derived from Misaki (https://github.com/hexgrad/misaki, Apache License
  2.0); the G2P model is a small BART grapheme-to-phoneme model.

The Apache License 2.0 text is in LICENSE-Apache-2.0.txt.
"""


def npy_payload(raw: bytes) -> bytes:
    if raw[:6] != b"\x93NUMPY":
        raise SystemExit("voices-v1.0.bin entry is not .npy")
    major = raw[6]
    if major == 1:
        header_len = int.from_bytes(raw[8:10], "little")
        start = 10 + header_len
    else:
        header_len = int.from_bytes(raw[8:12], "little")
        start = 12 + header_len
    header = raw[start - header_len:start].decode("latin1")
    if "'<f4'" not in header or "(510, 1, 256)" not in header:
        raise SystemExit(f"unexpected voice array header: {header!r}")
    payload = raw[start:]
    if len(payload) != VOICE_BYTES:
        raise SystemExit(f"voice payload is {len(payload)} bytes, want {VOICE_BYTES}")
    return payload


def main() -> None:
    workdir, out = sys.argv[1], sys.argv[2]
    entries = {}

    with open(os.path.join(workdir, "kokoro-v1.0.int8.onnx"), "rb") as f:
        entries["kokoro-v1.0.int8.onnx"] = f.read()

    with zipfile.ZipFile(os.path.join(workdir, "voices-v1.0.bin")) as voices:
        for voice in VOICES:
            entries[f"voices/{voice}.bin"] = npy_payload(voices.read(f"{voice}.npy"))

    with zipfile.ZipFile(os.path.join(workdir, "ane.zip")) as ane:
        for source, dest in ANE_FILES.items():
            entries[dest] = ane.read(source)
        for name in ane.namelist():
            parts = name.split("/")
            if name.endswith("/") or any(p.startswith("._") or p == "__MACOSX" for p in parts):
                continue
            if len(parts) >= 3 and parts[0] == "kokoro-82m-coreml" and parts[1] in ANE_DIRS:
                entries["/".join(parts[1:])] = ane.read(name)

    for bundle in ANE_DIRS:
        if not any(k.startswith(bundle + "/") for k in entries):
            raise SystemExit(f"{bundle} missing from the Core ML pack")

    with open(os.path.join(workdir, "LICENSE-Apache-2.0.txt"), "rb") as f:
        entries["LICENSE-Apache-2.0.txt"] = f.read()
    entries["NOTICE.txt"] = NOTICE.encode("utf-8")

    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", compression=zipfile.ZIP_STORED, allowZip64=False) as z:
        for name in sorted(entries):
            info = zipfile.ZipInfo(f"{TOP}/{name}", date_time=(1980, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_STORED
            info.create_system = 3
            info.external_attr = 0o100644 << 16
            z.writestr(info, entries[name])
    with open(out, "wb") as f:
        f.write(buffer.getvalue())
    print(f"packed {len(entries)} files ({len(VOICES)} voices) into {out}")


if __name__ == "__main__":
    main()
