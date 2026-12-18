# Kokoro TTS Architecture (iOS)

Read Aloud degrades **Core ML Kokoro → ONNX Runtime Kokoro → Apple
`AVSpeechSynthesizer`**, and which Kokoro engine is eligible depends on the OS
line.

## Engines

| Engine | Type | When |
|---|---|---|
| `CoreMLKokoroTTSService` | FluidAudio `KokoroAneManager` | **iOS 27+**, Core ML pack installed, no recorded crash |
| `OnnxKokoroTTSService` | ONNX Runtime (C API) + FluidAudio English frontend | **iOS 26.x**, or iOS 27+ after repeated Core ML crashes |
| `SystemTTSService` | Apple `AVSpeechSynthesizer` | Default, and whenever no Kokoro pack is installed |

Selection is `ReaderTTSEngineKind.effective` + `ensureEngineForPlayback()` on
every start, so a finished install is used without relaunching.

### Why iOS 26 does not use Core ML

Core ML Kokoro faults with a `SIGSEGV` inside `libBNNS`
(`BNNSGraphContextExecute_v2`) on the 26.x line — FluidAudio #817 / #844.
Three properties make it undefendable in-process:

- It is **time/environment-gated, not input-gated**: #817 reports the same
  binary going 40/40 pass in the morning to 0/15 crash the same evening on one
  iPhone 17e running iOS 26.5.
- **`cpuOnly` does not avoid it**, because `cpuOnly` *is* BNNS.
- A `SIGSEGV` **cannot be caught**, so there is no `do/catch` and no runtime
  degradation — the app simply dies mid-sentence.

Upstream scopes the bug to 26.x (`KokoroAneComputeUnits.aneTailCpu`: "the
libBNNS segfault is a 26.x-line bug"). So Kudos does not gamble a hard app
kill: on iOS 26 Kokoro means the ONNX Runtime engine, which is why it and its
voice-pack download are still first-class and not dead weight.

## Neural Engine routing (iOS 27+)

`KokoroAneComputeUnits.default` — upstream's own measured, OS-aware placement:

- Albert, PostAlbert, Alignment, Prosody, Vocoder → `cpuAndNeuralEngine`
- Noise, Tail (iSTFT) → `cpuOnly` on iOS 27

Noise and Tail are **fp32-only** graphs (the `sin(cumsum)` phase math collapses
in fp16), so the fp16 ANE can take none of them regardless; on iOS 27 they use
CPU rather than GPU because Metal aborts intermittently inside MPSGraph under
Core ML (#843, FB24243070). This is already "the ANE for every workload the ANE
is better at" — Kudos does not second-guess it per stage.

### Degradation after a crash

`KokoroAneHealth` writes a marker file immediately before each synthesis and
removes it immediately after. A marker still present at the next launch means
the process died mid-synthesis — the only available signal, given the fault is
uncatchable. Escalation is per-device and permanent:

| strikes | behaviour |
|---|---|
| 0 | `KokoroAneComputeUnits.default` — ANE per stage |
| 1 | Core ML, every stage `cpuOnly` |
| 2+ | Core ML abandoned; ONNX Runtime takes over |

`KokoroAneHealth.reset()` clears the record.

## Text handling

Readium emits a content element per HTML block **and** each `<br>`. Units
split by a `<br>` share a `cssSelector` and become a `.line` pause (0.22 s)
rather than running prose; adjacent `<p>`s do not share a selector and keep
`.paragraph`. Core ML playback uses `TTSSpeechUnit.kokoroUtterances`:
semantic blocks (heading / paragraph / dialogue / scene break), conservative
apostrophe normalization, phoneme-aware packing toward ~175 IPA characters,
and structure-based pauses after Kokoro's edge silence is trimmed. Apple TTS
uses `packedChunks`, which now splits at a shared `cssSelector` (`<br>`
seam) into separate `AVSpeechUtterance`s; `postUtteranceDelay` carries the
pause. Adjacent `<p>`s still pack together. See
`docs/TTS_KOKORO_NATURALNESS.md`.

A phoneme string over `KokoroAneConstants.maxPhonemeLength` (510) makes
`KokoroAneVocab.encode` throw, which would end Read Aloud for the whole
chapter. `prepareClip` splits by sentence, then by word, then — for an
unspaced CJK run, a long URL, or a keysmash — halves the raw text.

Output is 24 kHz mono Float32 PCM, played through `AVAudioEngine`.

## The pack

First install downloads
`https://github.com/cidy02/kudos-ao3-reader/releases/download/<tag>/kokoro-ane-coreml-fp16.zip`
(SHA-256 pinned in `KokoroGitHubPack`), verified in bounded chunks and
extracted memory-mapped so a ~180 MB archive does not sit in RAM twice. It
unpacks into FluidAudio's **Application Support** cache (not Caches, which the
system can reclaim), then compiles for ANE (~20 s cold, ~0.3 s warm).
FluidAudio is never pointed at Hugging Face. The install marker is versioned to
the release tag, so bumping the tag re-installs everywhere.

### Voices

A voice pack is a flat `[510, 256]` little-endian fp32 style-vector blob
(522,240 bytes) — **not** precision-dependent. fp16 vs int8 describes the
*model weights*; these vectors are identical either way, so the fp16 Core ML
pack and the ONNX pack carry the very same Kokoro v1.0 voice files.

FluidInference publishes only `af_heart.bin` for the ANE variant, but
hexgrad/Kokoro-82M ships every voice as a `.pt` whose `<name>/data/0` zip
member is precisely that raw payload — verified byte-identical to
FluidInference's published `af_heart.bin`. So
`Scripts/pack-kokoro-ane-github-release.sh` builds all **28 English voices**
(`af_*`, `am_*`, `bf_*`, `bm_*`) with the Python stdlib alone, no torch and no
numpy. Other locales are excluded: they need a G2P frontend the English variant
does not have.

`KokoroVoiceCatalog` reads whatever `.bin` files the installed pack actually
contains and derives locale and gender from the identifier (`a` American, `b`
British; `f` female, `m` male). Republishing the pack with more voices
therefore needs **no app change** beyond the tag and SHA in `KokoroGitHubPack`.

## The ONNX Runtime engine (iOS 26)

`OnnxKokoroTTSService` replaced the sherpa-onnx engine in December 2026.
sherpa-onnx turned text into phonemes with eSpeak NG, which is GPL; the new
engine has no eSpeak anywhere; what it adds is ONNX Runtime (MIT) and Kokoro
v1.0 data (Apache-2.0).

Per sentence (`TTSSpeechUnit.sentenceChunks`, unchanged):

1. **Text → IPA:** FluidAudio's `KokoroAneEnglishTextFrontend` (Kudos patch 8)
   — the same normaliser, Misaki lexicon (`us_lexicon_cache.json`), reader
   pronunciation overrides (`KokoroPronunciationStore`) and BART G2P fallback
   the Core ML engine uses, without loading the seven Core ML stages. Words
   sent to G2P are recorded for the pronunciation list, as on Core ML. If G2P
   fails on one word (any error but cancellation), that word is logged and
   skipped; the rest of the sentence still reads.
2. **IPA → tokens:** `KokoroAneVocab` (`vocab.json`, 114 symbols), padded with
   0 at both ends. IPA longer than `KokoroPhonemeBudget.splitThreshold` is
   split by sentence, word, then halves, as in `prepareClip`.
3. **Tokens → audio:** one ONNX Runtime run of the Kokoro v1.0 model
   (`tokens` int64 `[1, N]`, `style` float `[1, 256]`, `speed` float `[1]` →
   `audio` float, 24 kHz). Input names are read from the model, and so is the
   speed input's element type: float or double gets the speed as is; an int32
   or int64 speed (some community exports) gets it rounded to a whole number,
   at least 1. A token input that is not int64 fails at load. The audio's
   diagnostics, energy envelope and debug log line are computed on the
   synthesis queue with the run, not on the main actor. The style is row
   `N − 1` (phonemes, pads excluded)
   of the voice's `[510, 256]` table — the reference rule. The C shim is
   `Features/ReaderReadium/KudosKokoroOnnx.c` over ONNX Runtime's C API
   (bridged through `Kudos-Bridging-Header.h`), compiled as a stub off iOS.
   "Core ML (Experimental)" asks ONNX Runtime for its Core ML execution
   provider with `MLComputeUnits = CPUAndGPU` (not `ALL`, whose widest choice
   includes the CPU/BNNS path behind the iOS 26 libBNNS fault) and falls back
   to CPU if the session cannot be built.

Playback, pause/resume, the 1.5 s queue floor, structural pauses, energy
pulses and `onAudible` / `onSpokenRange` highlighting are the sherpa engine's
code, unchanged.

**G2P crash guard.** BART G2P is the one Core ML model this engine runs (only
for words no lexicon knows, on `.cpuAndGPU`, patch 2). `KokoroOnnxG2PHealth`
keeps a marker file like `KokoroAneHealth`'s, but only around the G2P Core ML
steps: loading the G2P models and guessing each unknown word (patch 8's
`setNeuralFallbackBracket` hook), not the lexicon work around them. Brackets
can overlap (an old and a new speak task, the Settings preview engine and the
reader engine), so a process-wide, lock-protected counter writes the marker
on 0 → 1 and removes it on 1 → 0. The marker holds the environment stamp
(app version and build, OS version and build via `kern.osversion`) it was
written under. A marker surviving to the next launch is one strike, charged to
the stamp read from the marker, not the one the new launch runs under — a
crash just before an update does not count against the new build. Two strikes
under the same stamp (two separate crashed launches, as in `KokoroAneHealth`)
turn neural G2P off, and unknown words are then skipped rather than guessed.
Strikes lapse when the app or OS build changes, and Read Aloud's Developer
Settings has a "Re-enable neural G2P" button (`KokoroOnnxG2PHealth.reset()`),
which applies the next time a Kokoro (ONNX) engine loads. Only words
actually sent to G2P are reported to the pronunciation list, and a cancelled
sentence (stop, skip) phonemizes and guesses nothing more.

**Packs.** Both are pinned by URL, size and SHA-256 in
`KokoroModelConfiguration.swift`:

- **Int8** — `kokoro-onnx-v1_0-int8.zip` (119,019,524 bytes) on this repo's
  GitHub Releases, tag `kokoro-onnx-v1_0-1`, built deterministically by
  `Scripts/pack-kokoro-onnx-github-release.sh` from thewh1teagle/kokoro-onnx
  release `model-files-v1.0` (`kokoro-v1.0.int8.onnx`, the 28 English voices
  of `voices-v1.0.bin`) plus the vocab, lexicon and G2P files of the Core ML
  pack. One stored zip, unpacked with `MiniZip` into
  `TTS_Models/kokoro-onnx-v1_0/`. The G2P files are copied into FluidAudio's
  G2P cache folder (`Models/kokoro/`) when missing.
- **FP32** — `kokoro-v1.0.onnx` (325,532,387 bytes) straight from the
  kokoro-onnx release; `KokoroFP32Installer` assembles it with the Int8 pack's
  support files and fingerprints the result before it can be used.

**Old sherpa packs.** The v0.19 model, voices and eSpeak data cannot be read by
the new engine. `TTSDownloadManager` deletes `kokoro-int8-en-v0_19/` and
`kokoro-en-v0_19/` at launch, Settings explains that the Voice Pack must be
downloaded again, a saved `int8-v0.19` / `fp32-v0.19` choice maps to its v1.0
counterpart, and a saved sherpa speaker number (`"0"`…`"10"`) maps to the
v1.0 voice of the same name (`"0"`, the v0.19 blend, becomes `af_heart`).

## FluidAudio

`Packages/FluidAudio` is **gitignored**, like `Vendor/` (PDFium). The repo
tracks the pinned upstream revision plus a patch, not the 6.4 MB tree.
Run `Scripts/fetch-fluidaudio.sh` on a fresh clone; the eight patches are
documented in the generated `KUDOS_PATCHES.md`. Patch 8 adds the public
`KokoroAneEnglishTextFrontend` the ONNX engine uses. Each install carries a
stamp (commit plus a hash of the script and patch); a re-run without `--force`
refuses a stale or unstamped tree, and `--check` is what `verify.sh` and
`build-unsigned-ipa.sh` run before building.

FluidAudio's LuxTTS engine is not built at all: the script deletes
`Sources/FluidAudio/TTS/LuxTts` (its G2P was built to reproduce espeak-ng's
behaviour, and its lexicon was harvested from espeak-ng output), and the patch
removes the `Repo.luxtts` and `TtsBackend.luxtts` cases, `ModelNames.LuxTts`,
their switch arms, and the package's resource rule. Kudos never used LuxTTS.

Foreground ANE needs no extra entitlement. Background ANE on iOS 27 would need
`com.apple.developer.background-tasks.continued-processing.inference` (not
added; provisioning-gated). The audio background mode still keeps playback
alive.

## Settings

The Read Aloud section offers the one download the device can actually use:
"Kokoro (Neural Engine)" on iOS 27+, or the ONNX voice pack (with its
Int8/FP32 model and execution-provider pickers) on iOS 26.x. Offering both
would invite a ~180 MB download that will never be loaded.
