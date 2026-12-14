# Read Aloud licences (checked 2026-12-14)

Best-effort check from what each project states about itself. Not a legal opinion. huggingface.co could not be
opened from the cloud machine, so Hugging Face model cards were read through a web fetch and GitHub licences were
read from the repositories' LICENSE files.

| Part | Where Kudos gets it | Licence | Evidence |
|---|---|---|---|
| Kokoro-82M weights (v1.0) | kokoro-onnx GitHub release `model-files-v1.0`, repacked into the Kudos pack | Apache-2.0 | hexgrad/Kokoro-82M model card (`license: apache-2.0`); hexgrad/kokoro LICENSE (Apache-2.0); kokoro-onnx README |
| Kokoro voices (voices-v1.0.bin, 28 English voices) | same release | Apache-2.0 (assumed from the repository licence) | The voices live in the Apache-2.0 hexgrad/Kokoro-82M repository; VOICES.md states no separate licence. Kokoro was trained on "permissive/non-copyrighted audio", including CC BY 3.0 and CC BY 4.0 sets, so no voice is a clone of a real person's licensed voice |
| Kokoro Core ML graphs (iOS 27+ engine) | FluidInference/kokoro-82m-coreml, re-hosted as a Kudos GitHub release | Apache-2.0 | model card body "License: apache-2.0"; derived with permission from laishere/kokoro-coreml (Apache-2.0 LICENSE) |
| English phonemizer code | FluidAudio (pinned, patched) | Apache-2.0 | FluidAudio LICENSE; the pinned sources contain no eSpeak |
| Misaki lexicon (us_lexicon_cache.json) | FluidInference/kokoro-82m-coreml, built from Misaki's us_gold/us_silver | Apache-2.0 | hexgrad/misaki LICENSE (Apache-2.0) and the misaki dataset card (`apache-2.0`) |
| BART G2P model (G2PEncoder/G2PDecoder) | FluidInference/kokoro-82m-coreml | Apache-2.0 (repository licence) | No separate card names its training data |
| ONNX Runtime | csukuangfj/onnxruntime-libs 1.27.1 (prebuilt static xcframework of microsoft/onnxruntime v1.27.1) | MIT | microsoft/onnxruntime LICENSE at tag v1.27.1. The onnxruntime-libs repository has no LICENSE file; its iOS workflow builds Microsoft's tag with Microsoft's iOS framework settings (Core ML + XNNPACK, `--no_kleidiai`) |
| Components built into the ONNX Runtime static library | same binary | see list below | ONNX Runtime v1.27.1 `cmake/deps.txt`, `cmake/external/onnxruntime_external_deps.cmake`, `cmake/external/xnnpack.cmake`; licence texts in its `ThirdPartyNotices.txt` |

Components built into the ONNX Runtime static library (iOS framework build): abseil (Apache-2.0), Boost.Mp11
(BSL-1.0), coremltools model format (BSD-3-Clause), cpuinfo (BSD-2-Clause), date (MIT), Eigen (MPL-2.0, header-only;
eigen-mirror commit 1d8b82b0 plus ORT's two s390x build patches), FlatBuffers (Apache-2.0), FP16 (MIT), FXdiv (MIT), KleidiAI (Apache-2.0; pulled in by XNNPACK on arm64 —
`--no_kleidiai` only turns it off in MLAS), Microsoft GSL (MIT), nlohmann/json (MIT), ONNX (Apache-2.0), protobuf
(BSD-3-Clause), psimd (MIT), pthreadpool (BSD-2-Clause), RE2 (BSD-3-Clause), SafeInt (MIT), XNNPACK (BSD-3-Clause).
FP16, FXdiv, psimd and pthreadpool are not in ORT's ThirdPartyNotices.txt; their texts are in each project's LICENSE.
This list is from the build files, not from inspecting the binary's symbols.

Removed: sherpa-onnx (Apache-2.0, but it linked espeak-ng, GPL-3.0) and the Kokoro v0.19 pack with
espeak-ng-data.

Decision (2026-12-14, best effort, owner asked for it): accept the voices, the lexicon and the G2P model as
Apache-2.0 on the strength of the repository licences above. Open points are in REVIEW-LATER.md.
