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
| ONNX Runtime | csukuangfj/onnxruntime-libs 1.27.1 | MIT | package LICENSE |

Removed: sherpa-onnx (Apache-2.0, but it linked espeak-ng, GPL-3.0) and the Kokoro v0.19 pack with
espeak-ng-data.

Decision (2026-12-14, best effort, owner asked for it): accept the voices, the lexicon and the G2P model as
Apache-2.0 on the strength of the repository licences above. Open points are in REVIEW-LATER.md.
