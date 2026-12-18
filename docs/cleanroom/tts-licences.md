# Read Aloud licences (checked 2026-12-14)

Best-effort check from what each project states about itself. Not a legal opinion. huggingface.co could not be
opened from the cloud machine, so Hugging Face model cards were read through a web fetch and GitHub licences were
read from the repositories' LICENSE files.

| Part | Where Kudos gets it | Licence | Evidence |
|---|---|---|---|
| Kokoro-82M weights (v1.0) | kokoro-onnx GitHub release `model-files-v1.0`, repacked into the Kudos pack | Apache-2.0 | hexgrad/Kokoro-82M model card (`license: apache-2.0`); hexgrad/kokoro LICENSE (Apache-2.0); kokoro-onnx README |
| Kokoro voices (voices-v1.0.bin, 28 English voices) | same release | Apache-2.0 (assumed from the repository licence) | The voices live in the Apache-2.0 hexgrad/Kokoro-82M repository; VOICES.md states no separate licence. The model card says Kokoro was trained on "permissive/non-copyrighted audio", including CC BY 3.0 and CC BY 4.0 sets. Which speakers each voice was made from is not published, so speaker provenance is unverified (REVIEW-LATER) |
| Kokoro Core ML graphs (iOS 27+ engine) | FluidInference/kokoro-82m-coreml, re-hosted as a Kudos GitHub release | Apache-2.0 | model card body "License: apache-2.0"; derived with permission from laishere/kokoro-coreml (Apache-2.0 LICENSE) |
| English phonemizer code | FluidAudio (pinned, patched) | Apache-2.0 | FluidAudio LICENSE. The English frontend Kudos uses (Misaki lexicon + BART G2P) does not use eSpeak. The pinned sources also contain FluidAudio's LuxTTS engine, whose G2P code mirrors espeak's behaviour and whose lexicon was harvested from espeak-ng output; Kudos removes all LuxTTS code and data before building (see Excluded below) |
| Other code FluidAudio compiles into the app | FluidAudio's FastClusterWrapper target, its VBx port, its NemoTextProcessing binary target | fastcluster BSD-2-Clause; VBx Apache-2.0; NemoTextProcessing Apache-2.0 (NeMo Text Processing Apache-2.0; rustfst, flate2 and other crates MIT OR Apache-2.0, taken as Apache-2.0) | FluidAudio's `ThirdPartyLicenses/` (fastcluster-LICENSE.md, vbx-LICENSE.md, NemoTextProcessing-LICENSE.md) at commit 4dbf4f9 |
| Misaki lexicon (us_lexicon_cache.json) | FluidInference/kokoro-82m-coreml, built from Misaki's us_gold/us_silver | Apache-2.0 | hexgrad/misaki LICENSE (Apache-2.0) and the misaki dataset card (`apache-2.0`) |
| BART G2P model (G2PEncoder/G2PDecoder) | FluidInference/kokoro-82m-coreml | Apache-2.0 (repository licence) | No separate card names its training data |
| ONNX Runtime | csukuangfj/onnxruntime-libs 1.27.1 (static xcframework built by that repository's CI from microsoft/onnxruntime's v1.27.1 tag; not a Microsoft-published binary) | MIT | microsoft/onnxruntime LICENSE at tag v1.27.1. The onnxruntime-libs repository has no LICENSE file; its iOS workflow builds Microsoft's tag with ONNX Runtime's iOS framework build settings (Core ML + XNNPACK, `--no_kleidiai`) |
| Components built into the ONNX Runtime static library | same binary | see list below | ONNX Runtime v1.27.1 `cmake/deps.txt`, `cmake/external/onnxruntime_external_deps.cmake`, `cmake/external/xnnpack.cmake`; licence texts in its `ThirdPartyNotices.txt` |

Components built into the ONNX Runtime static library (iOS framework build): abseil (Apache-2.0), Boost.Mp11
(BSL-1.0), coremltools model format (BSD-3-Clause), cpuinfo (BSD-2-Clause), date (MIT), Eigen (MPL-2.0, header-only;
eigen-mirror commit 1d8b82b0 plus ORT's two s390x build patches), FlatBuffers (Apache-2.0), FP16 (MIT), FXdiv (MIT), KleidiAI (Apache-2.0; pulled in by XNNPACK on arm64 —
`--no_kleidiai` only turns it off in MLAS), Microsoft GSL (MIT), nlohmann/json (MIT), ONNX (Apache-2.0), protobuf
(BSD-3-Clause), psimd (MIT), pthreadpool (BSD-2-Clause), RE2 (BSD-3-Clause), SafeInt (MIT), XNNPACK (BSD-3-Clause).
This list is from the build files; a check of the binary's symbols confirmed it.

Licence texts in the app (decision 2026-12-14: reproduce them, since the static xcframework ships no licence files):
`kudos-ao3-reader/Legal/ThirdPartyNotices.txt` reproduces, under ONNX Runtime, the full text and copyright lines of
every non-Apache component above (Boost.Mp11, coremltools, cpuinfo, date, FP16, FXdiv, GSL, nlohmann/json, protobuf,
psimd, pthreadpool, RE2, SafeInt, XNNPACK), each taken from the project's own licence file at the version ORT v1.27.1
pins in `cmake/deps.txt` (Boost's from ORT's ThirdPartyNotices.txt), and the full MPL-2.0 text for Eigen with where its
source, as built, is available (eigen-mirror commit 1d8b82b0 plus ORT's `cmake/patches/eigen`). The Apache-2.0
components (abseil, FlatBuffers, KleidiAI, ONNX) are covered by the Apache-2.0 text already in the file; abseil,
FlatBuffers and ONNX have no NOTICE file at their pinned tags, and ORT's notices carry none for KleidiAI (its tag could
not be opened from the cloud machine to check). Under FluidAudio the file reproduces the fastcluster BSD text and
names VBx's and NemoTextProcessing's Apache-2.0 attributions (with text-processing-rs's NOTICE, read at its v0.3.0
tag), from FluidAudio's `ThirdPartyLicenses/`.

Open point: NemoTextProcessing also links small Rust crates through rustfst and flate2, some MIT-only (for example
nom). The MIT text is in the file, but each crate's own copyright line is not, because which crates end up in the
xcframework could not be established from here (it needs `cargo tree` for the `fst-engine` feature at v0.3.0).

Excluded (best-effort decision, 2026-12-14): FluidAudio's LuxTTS engine, whole. Its G2P lexicon
(`TTS/LuxTts/G2p/Resources`) is described in FluidAudio's own source comments as harvested from espeak-ng output,
and its G2P Swift code mirrors espeak's clause-level behaviour. Kudos never uses LuxTTS, so
`Scripts/fetch-fluidaudio.sh` deletes `Sources/FluidAudio/TTS/LuxTts` and its upstream doc, and
`Scripts/fluidaudio-kudos.patch` drops the resource rule and every remaining reference (the `Repo.luxtts` and
`TtsBackend.luxtts` cases, `ModelNames.LuxTts` and their switch arms). None of the LuxTTS code or data is
compiled into or shipped with the app.

Removed: sherpa-onnx (Apache-2.0, but it linked espeak-ng, GPL-3.0) and the Kokoro v0.19 pack with
espeak-ng-data.

Decision (2026-12-14, best effort, owner asked for it): accept the voices, the lexicon and the G2P model as
Apache-2.0 on the strength of the repository licences above. Open points are in REVIEW-LATER.md.

## Pinned ONNX Runtime build (until the move to Microsoft's)

The iOS app links ONNX Runtime through a third-party Swift package, pinned exactly so the binary cannot change under
it. These are the values to check against if the pin is touched:

- Package: `https://github.com/csukuangfj/onnxruntime-libs`, `exactVersion` 1.27.1 in `project.pbxproj`
  (`XCRemoteSwiftPackageReference "onnxruntime-libs"`), resolved to revision
  `1fbef5f2a1b5c2691fe9411243f3a8afe9a0b169` in `Package.resolved`; the app uses its product `OnnxRuntimeKit`.
- Binary: the package's `OnnxruntimeIOS` binary target,
  `https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.27.1/onnxruntime-ios-static-xcframework-1.27.1.xcframework.zip`,
  SwiftPM checksum `985deaff345c7bcfbe4979b2daeec09d7a745b1e9cb73f37f4077364eb578e62`. SwiftPM refuses the download
  if the checksum differs.
- Provenance: built by that repository's CI from Microsoft's `v1.27.1` tag (see the ONNX Runtime row above). It is
  not a Microsoft-published binary, and the repository has no LICENSE file of its own; ONNX Runtime's MIT licence and
  the component list above come from Microsoft's tag.
- Notices: `kudos-ao3-reader/Legal/ThirdPartyNotices.txt`, under ONNX Runtime, as described above. A new pin, from
  this package or Microsoft's, needs the component list and those notices worked out again from its own tag.

Microsoft's own Swift package (`microsoft/onnxruntime-swift-package-manager`) is the planned replacement, so that
Microsoft publishes the binary. As of 2026-12-18 the newest release seen there was 1.24.2 (older than this pin), and no
1.32.0 release was found; see REVIEW-LATER.md.
