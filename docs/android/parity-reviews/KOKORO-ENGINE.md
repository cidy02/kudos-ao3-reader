# KOKORO-ENGINE: Kokoro v1.0 on ONNX Runtime, without eSpeak NG

Branch `claude/android-parity-kokoro-engine`, cut from `claude/android-parity-merge`.
Background: READ-15 (`claude/android-parity-read-15`). The owner decided on 2026-12-15 to replace
sherpa-onnx + eSpeak NG (GPL) with Kokoro v1.0 on onnxruntime-android (MIT) and a permissive
frontend.

**Status: built, unit-tested and switched off.** Today's sherpa voices stay the shipping engine.
The new engine reads once three things are in place:

1. KOKORO-G2P's frontend has landed and is joined in `KokoroV1Frontend`.
2. The owner has published the voice pack.
3. The app is built with `-Pkudos.kokoroV1=true`.

## What changed, and the iOS files followed

All new code is in `android/app/src/main/java/io/github/cidy02/kudos/reader/speech/kokoro/`.

| Android | What it does | iOS / reference followed |
| --- | --- | --- |
| `KokoroPhonemizer.kt` | `fun interface KokoroPhonemizer { fun phonemize(text: String): String }`: the seam KOKORO-G2P's `KokoroEnglishPhonemizer` plugs into | FluidAudio G2P call in `CoreMLKokoroTTSService.prepareClip` |
| `KokoroVocab.kt` | Misaki phonemes → ids, one code point at a time; unknown symbols dropped; `[0, ids…, 0]`. Reads the vocab from the pack (`config.json["vocab"]` of kokoro-onnx, 114 symbols) | FluidAudio `KokoroAneVocab.encode`; kokoro-onnx `tokenize` |
| `KokoroVoiceStyle.kt` | A voice's little-endian float table (510 × 256, rows taken from the data); row = `clamp(tokens − 1, 0, rows − 1)` | FluidAudio `KokoroAneVoicePack.slice`; hexgrad and kokoro-onnx `voice[len − 1]` |
| `KokoroUtteranceSplitter.kt` | Above 400 phonemes, halve at the middle sentence, else the middle word, else the middle character, and phonemize again. Each piece is then cut to the model's 510 at sentence, clause and space marks, and the cuts are packed back together | `CoreMLKokoroTTSService.prepareClip`, `ReaderSpeechTuning.defaultSplitThreshold` (400), `KokoroPhonemeBudget.modelLimit` (510); kokoro-onnx `split_phonemes` / `_pack` |
| `KokoroInference.kt`, `OrtKokoroInference.kt` | Graph I/O: `tokens` int64 `[1, n]` (or `input_ids`), `style` float `[1, 256]`, `speed` float `[1]` (int32 detected) → `audio` float, 24 kHz. This is the only file that imports `ai.onnxruntime` | kokoro-onnx `model-files-v1.0` (I/O checked with ONNX Runtime on the actual int8 file) |
| `KokoroV1Synthesizer.kt` | Text → pieces → padded ids + style row → one inference per piece; speed clamped to 0.5–2.0, per piece | `CoreMLKokoroTTSService` (`setRate`), FluidAudio `KokoroAneManager.runChain` |
| `KokoroV1Voices.kt` | The 28 English v1.0 voices, sorted by identifier, named by the capitalised part after `_`, default `af_heart`; the sherpa v0.19 speaker table and the index → name migration | `KokoroVoiceCatalog.swift`, `Scripts/pack-kokoro-ane-github-release.sh` (VOICES); sherpa `scripts/kokoro/v0.19/generate_voices_bin.py` |
| `KokoroV1Pack.kt` | Pinned release asset (URL, SHA-256, size); manifest; file-by-file SHA verify; safe unzip; staged install with a swap; install marker | `KokoroGitHubPack.swift`, `CoreMLKokoroPackInstaller.swift`, `KokoroAneAvailability.isPackInstalled` |
| `KokoroV1PackWorker.kt` | WorkManager download of the v1 pack, using `TTSDownloadWorker`'s progress, phase and error keys so `VoicePackState` and the reader read it unchanged | `CoreMLKokoroPackInstaller.fetchAndUnpack` |
| `KokoroV1TTSController.kt` | `TTSService` on the existing playback path: `TextChunker` stretches, one streaming 24 kHz float `AudioTrack`, and the same pause/resume/stop/status as `KokoroTTSController` | `CoreMLKokoroTTSService` (`setPitch` no-op, voice fallback to default) |
| `KokoroEngineSwitch.kt` | One place that says which engine, pack, worker and "installed" check the app uses | — |
| `KokoroV1Frontend.kt` | Returns `null` until the KOKORO-G2P adapter is added (see "Left for others") | — |
| `MiniBartG2P.kt` | Greedy seq2seq runner for the out-of-vocabulary fallback, behind `Tokenizer`/`Step` interfaces, plus `ArpabetToMisaki`. **Not wired: the model was not obtained** (TODO below) | FluidAudio BART G2P (same kind of model) |

Existing files changed:

- `gradle/libs.versions.toml`: `onnxruntime = "1.32.0"` and `onnxruntime-android`.
- `app/build.gradle.kts`: the `kudos.kokoroV1` property, `BuildConfig.KOKORO_V1`, and the
  dependency split described under Decisions.
- `Scripts/fetch-sherpa-onnx.sh`: also extracts `sherpa-onnx-1.13.6-classes.jar` from the
  pinned AAR (for the v1 build's compile classpath). `.gitignore` ignores it.
- `AutomaticTTSService`, `ReaderSpeechController`, `settings/ListeningSpeechSettings.kt`: these now
  ask `KokoroEngineSwitch` instead of `TTSDownloadWorker`. With the switch off, each call is the
  call it replaced. With it on, the Listening page uses iOS's Core ML pack wording (GitHub Releases,
  "Download Kokoro Voice Pack?", "78 MB").
- `SettingsRepository.migrateSpeechVoiceToKokoroV1()`, run once from `KudosApplication` only in a
  v1 build. It is described under Decisions.
- New script `android/Scripts/build-kokoro-v1-pack.sh`, also described below.

## Licences verified

- **onnxruntime-android 1.32.0** (Maven Central): the POM `<licenses>` says "MIT License". It has
  no dependencies. The AAR's SHA-1 matched Maven's `.sha1`.
- **Kokoro-82M v1.0 weights**: Apache-2.0. Checked from hexgrad/kokoro's LICENSE at commit
  `dfb907a0`, which ships in the pack.
- **kokoro-onnx** (ONNX export, `config.json` vocab): MIT. LICENSE at commit `3596b267`, shipped in
  the pack.
- **Misaki** lexicons (us_gold, us_silver): Apache-2.0. LICENSE at commit `fba12365`, shipped in
  the pack.
- **eSpeak NG**: nothing from it is downloaded, packed or linked on the v1 path. The v1 build
  packages no sherpa-onnx native code.
- **mini-bart-g2p**: not verified, because it is on Hugging Face, which this project cannot reach.
  Nothing stands in for it.

## Sizes

**ONNX Runtime 1.32.0 natives per ABI** (`libonnxruntime.so` + `libonnxruntime4j_jni.so`). All are
16 KB page-aligned.

| ABI | Bytes |
| --- | --- |
| arm64-v8a | 36,307,784 + 122,192 |
| armeabi-v7a | 25,791,836 + 89,588 |
| x86 | 43,328,156 + 102,684 |
| x86_64 | 44,970,184 + 109,432 |
| **Total** | **about 150.8 MB** |

For comparison:

- sherpa-onnx 1.13.6 ships about 125.5 MB of natives across the four ABIs. Its own ONNX Runtime is
  1.27.1, 21.7 MB on arm64.
- ONNX Runtime 1.22.0 is 18.2 / 13.2 / 21.5 / 21.9 MB (arm64 / v7a / x86 / x86_64), also 16 KB
  aligned.

So a universal APK on 1.32 grows by about 25 MB over today's. The per-ABI splits are what Play
users download.

**The voice pack zip `kokoro-v1_0-onnx-en.zip`:**

- 77,898,299 bytes;
- SHA-256 `f139676425edf8ae262b7bdc3b50cc17151627bb7517e8f3b82cb0fac24ce5ce`;
- 36 files, 113,115,223 bytes unpacked: the int8 model (92.4 MB), the vocab, 28 voices × 522,240
  bytes, the Misaki gold and silver lexicons, three licence texts and the manifest.

The worker asks for 300 MB free during the install.

## The owner's publishing step

`KokoroV1Pack.kt` marks the constants with `OWNER-PUBLISH`. Nothing was uploaded.

1. Run `sh android/Scripts/build-kokoro-v1-pack.sh`. It needs curl, unzip and python3. It
   downloads pinned inputs from github.com only, checks each SHA-256, and writes a deterministic
   zip. Two runs here gave the same SHA.
2. Confirm that it prints SHA-256 `f1396764…24ce5ce` and 77,898,299 bytes. If it does not (for
   example, a different Python zlib), put the printed values into `EXPECTED_SHA256` and
   `EXPECTED_BYTES`.
3. `gh release create kokoro-v1_0-onnx-en-1 kokoro-v1_0-onnx-en.zip --repo cidy02/kudos-ao3-reader`.
   The tag and asset name must match `TAG` and `ZIP_NAME`, because `DOWNLOAD_URL` is built from
   them.
4. If mini-bart-g2p is added later: set `KOKORO_G2P_DIR` before step 1, then publish under a new
   tag (`…-en-2`) and update all four constants.

## Switching it on

```
sh android/Scripts/fetch-sherpa-onnx.sh   # also writes the sherpa classes jar the v1 build compiles against
cd android && ./gradlew assembleDebug -Pkudos.kokoroV1=true
```

It reads only once `KokoroV1Frontend.create` returns a phonemizer. Until then, the v1 build
downloads and verifies the pack, and then reports Kokoro as unavailable, so Automatic uses the
device voice.

## Removing sherpa-onnx afterwards

Once the pack is published, KOKORO-G2P is joined, and a phone check has passed:

1. Make ONNX Runtime `implementation` unconditionally. Delete the sherpa AAR/jar lines, the
   `kudos.kokoroV1` property and `BuildConfig.KOKORO_V1`.
2. Make `KokoroEngineSwitch` always choose v1 (or inline it), and run the voice migration
   unconditionally.
3. Delete `KokoroTTSController`, `TTSDownloadWorker`, `KokoroPronunciationLexicon`'s sherpa-only
   parts, `Scripts/fetch-sherpa-onnx.sh`, and the `sherpa` entries in the licence notices. Delete
   the old `files/tts_models/kokoro-int8-en-v0_19` folder once, on first launch.
4. Remove the `fetch-sherpa-onnx.sh` step from `.github/workflows/android.yml`. That is outside
   `android/`, so it is the owner's edit.

## Tests added

All are under `app/src/test/.../reader/speech/kokoro/` unless noted. They use fakes only, with no
model in CI.

- `KokoroVocabTest`: code-point tokenising, unknown symbols dropped, the padding, and table and
  config parsing. No iOS test covers FluidAudio's vocab.
- `KokoroVoiceStyleTest`: row selection (0→0, 1→0, 42→41, 510→509, 900→509), little-endian rows,
  510 × 256 from 522,240 bytes, and partial rows refused.
- `KokoroUtteranceSplitterTest`: the 400/510 constants (iOS `ReaderSpeechTuningTests`); sentence,
  word and character halving; nothing sayable; pieces always ≤ 510; cutting at sentence, clause and
  space; and a 200-sentence chapter that keeps its text and order.
- `KokoroV1SynthesizerTest`: padded ids; style row = tokens − 1 counted after unknown symbols are
  dropped; the last row for long input; no inference for a piece with nothing to say; speed
  clamp; close.
- `KokoroV1VoicesTest`: the 28 voices in order, names, and the default. Non-voices stay out of the
  picker, mirroring iOS `KokoroVoiceBlendTests.blendNamesSurviveFluidAudioAndStayOutOfThePicker`
  and `thePickerListsShippedVoicesOnlyEvenWithBlendsOnDisk`. All 11 sherpa indexes are covered.
- `KokoroV1PackTest`:
  - the URL is this repo's release asset, mirroring iOS
    `KokoroAneAvailabilityTests.githubPackURLIsThisReposReleaseAsset`;
  - the streamed hash equals the in-memory hash, and an empty file hashes, mirroring iOS
    `KokoroGitHubPackHashTests.chunkedFileHashMatchesInMemoryHash` and
    `emptyFileHashesWithoutHanging`;
  - manifest parse and refusal;
  - verify refuses a wrong size, hash, tag or format, a missing file, or an unlisted voice;
  - path traversal and entries outside the root are refused, and the entry and size limits hold;
  - install, reinstall and swap, with no leftover folders; a bad hash or bad file installs nothing;
  - the marker, mirroring iOS `usableForPlaybackTracksTheInstallMarkerOnly`.
- `MiniBartG2PTest`: ARPABET → Misaki, checked against us_gold strings (`həlˈO`, `θˈɔt`,
  `fˈɑðəɹ`, `bˈɜɹd`); non-ARPABET is refused; greedy decoding with a fake step; a decode that
  never ends gives null.
- `KokoroEngineSwitchTest`: the default build keeps the sherpa engine and its worker.
- `data/preferences/SettingsRepositoryKokoroV1MigrationTest`: "0" → af_heart, "1" → af_bella,
  "7" → bf_emma, "10" → bm_lewis; "11" is cleared; names and other strings are left alone; it runs
  only once.

Beyond CI, I compiled the pure classes and their tests in a scratch JVM project outside the repo
(40/40 passed). I also ran `OrtKokoroInference` and `KokoroV1Synthesizer` on desktop ONNX Runtime
1.32 against the real pack built by the script. With a fixed Misaki string standing in for the
frontend, 29 tokens of af_heart gave 2.6 s of 24 kHz audio with a 0.45 peak. The pack's
`af_heart.bin` is byte-identical to the array in kokoro-onnx's `voices-v1.0.bin`.

## Decisions, and how to reverse each

1. **A build-time switch, not a setting.**
   - Why: sherpa-onnx's AAR and onnxruntime-android both ship `lib/<abi>/libonnxruntime.so`.
     ONNX Runtime exports versioned symbols, and they do not overlap: sherpa's JNI needs
     `OrtGetApiBase@VERS_1.27.1`, while Maven 1.27.0 provides `@VERS_1.27.0` and 1.32.0 provides
     `@VERS_1.32.0` (plus 1.27.0 aliases). So the two cannot share an APK, whichever copy the
     packager keeps.
   - The default build packages sherpa and compiles against ONNX Runtime's API. A v1 build does
     the reverse.
   - Reverse: when sherpa goes (see above), delete the property. A runtime switch would only be
     possible by building sherpa-onnx against the same ONNX Runtime, which is not worth it for a
     stack that is going away.
2. **ONNX Runtime 1.32.0** (latest, 16 KB aligned) rather than 1.22.0 (half the size, also aligned).
   - Reverse: change `onnxruntime` in the catalog. The Java API used here is the same.
3. **Style row = token count − 1**, as FluidAudio, hexgrad and current kokoro-onnx do. sherpa uses
   the count itself. Reverse: `KokoroVoiceStyle.rowIndex`.
4. **Phonemes are counted by code point**, as FluidAudio counts its scalars. The vocab has the
   combining tilde as its own id. Reverse: `KokoroVocab.tokenize`.
5. **iOS's 400-phoneme halving, with a 510 hard cut as a backstop** (kokoro-onnx's cut order).
   iOS's `KokoroPauseAssembler` (edge trimming, per-boundary pauses) and utterance packer are
   not ported: Android keeps reading `TextChunker` stretches, as its sherpa engine does. Reverse:
   port them into `KokoroV1Synthesizer`/the controller.
6. **Speed is clamped to 0.5–2.0** (iOS `setRate`). An int32 speed input, if a future export has
   one, is rounded.
7. **No frontend means Unavailable**, not a crash or eSpeak. Automatic then uses the device
   voice, as with a broken pack. In a v1 build before KOKORO-G2P is joined, the Listening page
   therefore says that the installed pack could not be opened.
8. **Voice migration**:
   - Only in a v1 build, once, through the marker key `readerSpeechVoiceID.kokoroV1`.
   - Only an all-digit stored value is rewritten. An index becomes its speaker's v1.0 name, and the
     blended `af` (index 0) becomes `af_heart`, as READ-15 says. An index v1.0 cannot place is
     removed.
   - The key stays device-local (outside `KudosSettings` and the backup).
   - The controller also maps an index at read time, so a reading started before the migration
     finishes still gets the right voice.
   - Reverse: the sherpa build ignores names it does not know and reads with speaker 0, so
     going back to a default build needs no undo. Delete the marker key to run it again.
9. **Pack layout**:
   - Every file is listed with its size and SHA-256 in `manifest.json`, checked once at install.
     The launch check is the marker plus non-empty files, as iOS's `isPackInstalled` does.
   - Voices are raw `.bin` tables, not npz, so Android needs no npz reader.
   - Lexicons are carried for KOKORO-G2P.
   - Reverse: bump `Manifest.FORMAT` and the tag.
10. **The size label is "78 MB"**, the zip size. iOS's label is its own pack's size.
11. **The v1 pack keeps `TTSDownloadWorker`'s progress keys**, so `VoicePackState` and the reader
    need no change. The work name differs (`KokoroV1PackWorker`), so the two downloads never
    collide.

## Left for others / not done

- **Joining KOKORO-G2P.** In `KokoroV1Frontend.create`, return
  `KokoroPhonemizer { KokoroEnglishPhonemizer(...).phonemize(it) }`. Build it with the pack's
  `manifest.lexicons` and a `KokoroG2PFallback` from `MiniBartG2P`. This waits for both branches to
  land. Pronunciation corrections (`pronunciationScope`, READ-8) go through that frontend too; the
  controller only stores the scope.
- **mini-bart-g2p (TODO).** The model (`cisco-ai/mini-bart-g2p`, Apache-2.0 per its card) is on
  Hugging Face, which this project cannot reach, so it was neither fetched nor licence-checked.
  `MiniBartG2P` is written against the documented seq2seq shape: an encoder `input_ids` and
  `attention_mask`; a decoder `input_ids`, `encoder_hidden_states` and `encoder_attention_mask`;
  logits out; ARPABET tokens. Its `Step` and `Tokenizer` still need ONNX Runtime and tokenizer-file
  implementations. A person must:
  - fetch the ONNX export and tokenizer;
  - confirm the licence of the weights and of the training data;
  - record the real input and output names;
  - add the files under `g2p/` through `KOKORO_G2P_DIR`.
  Nothing GPL/LGPL or eSpeak-trained may stand in for it.
- **CI does not build the v1 variant.** Before switching it on, run
  `./gradlew :app:assembleDebug -Pkudos.kokoroV1=true` once. Adding that to CI is a
  `.github/workflows` change for the owner.
- **No iOS change is needed.**

## What only a real phone can check

- Real-time factor of the int8 model on ONNX Runtime CPU, with 2 threads (the default) against
  4. iOS uses the Neural Engine, so Android will be slower. Check whether synthesis keeps ahead of
  playback on a mid-range phone, or whether `AudioTrack` underruns between pieces.
- Peak memory: the 92 MB model plus the ONNX Runtime arena, and whether low-RAM phones kill the
  app mid-chapter.
- Voice quality and loudness against iOS for the same sentence and voice, and the pauses between
  pieces (iOS adds pauses that Android does not; see decision 5).
- The download on a real network: progress, cancel, retry, and resume after the process is killed.
- That a v1 APK loads `libonnxruntime.so` on 16 KB-page devices and on armeabi-v7a.

## CI

The final Android run is **49445342039** on `79df3ff9`, the last code commit. It failed three
times, each time only on the base's known problems:

- **`lintDebug`** fails with the base's 19 errors, the first in `support/ShakeDetector.kt`. That
  is fixed on another branch, and this branch adds no lint error.
- **Unit tests** ran 4,218 tests with 9 skipped. Each attempt had 1–2 failures, in different
  timing-sensitive Robolectric tests every time, and none in speech code:
  - attempt 1: `SettingsA66ParityTest.appearanceShowsSixNamedAccentsAndWarnsBeforeCustomPicker`,
    a DataStore `IOException` at `FileStorage.kt:114`;
  - attempt 2: the same test again;
  - attempt 3: `CommentsViewModelDraftTest.aPageChosenWhileChapterCommentsLoadIsNotOverwrittenByThem`
    and `ReadingLogServiceTest.readerViewModelRecordsLocatorActivityAndClampedListeningMode`
    (a timeout).

All of these also fail on other parity branches' runs.

The run before it, **49442425908** on `118603ef`, had the same code apart from an explicit
`: Unit` on `KokoroV1TTSController.initEngine`. It passed every unit test (`testDebugUnitTest`
green) and failed only on the base's `lintDebug`. The new Kokoro tests passed in every attempt.
`assembleDebug` and `assembleRelease` succeeded in all runs. `sh android/Scripts/check-invariants.sh`
passes locally.
