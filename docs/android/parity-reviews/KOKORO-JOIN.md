# KOKORO-JOIN: one working, eSpeak-free Kokoro v1.0 engine for Android

Branch `claude/android-parity-kokoro`. It was cut from `claude/android-parity-kokoro-engine`
(final `e1ab0697`), and `claude/android-parity-kokoro-g2p` (final `5e3d8ddf`) was merged into it
with `--no-ff`. Read KOKORO-ENGINE.md and KOKORO-G2P.md first. This note covers only the join.

**Status.** The v1 build (`-Pkudos.kokoroV1=true`) now has a frontend, so it reads aloud once the
owner publishes the voice pack. The default build is unchanged and still ships sherpa-onnx.

## The merge

Git merged the two branches with no conflict, since both were cut from `claude/android-parity-merge`
at `72a8c0e0`. **It did not compile, though.** Both branches declared
`object ArpabetToMisaki` in package `reader.speech.kokoro`:

- the engine's was at the bottom of `MiniBartG2P.kt` and took `List<String>`;
- the G2P's is in `ArpabetToMisaki.kt` and takes a `String`.

How it was resolved:

- KOKORO-G2P's object is kept. It is a superset: it also takes the non-CMUdict `AX`, `AXR`, `IX`,
  `UX`, `DX`, `EL`, `EM`, `EN`, `NX` and `WH`, and it treats a vowel with no stress digit as
  unstressed. Its review note documents it.
- It gained `convert(phones: List<String>)`, which joins the phones and converts them, so
  `MiniBartG2P` is unchanged.
- The engine's copy is deleted.
- `MiniBartG2PTest.anythingThatIsNotArpabetIsNotSpoken` asserted that `HH AX0 L OW1` is refused.
  It now asserts that `HH XX0 L OW1` is refused, because `AX` is accepted on purpose.
- One more behavioural difference: an `AH` with no digit was `ʌ` in the engine's table and is `ə`
  now. CMUdict and mini-bart-g2p always emit a digit, so it does not matter in practice.

Nothing else overlapped.

## Adapter design

All of it is in `reader/speech/kokoro/KokoroV1Frontend.kt`.

### `KokoroV1Frontend.create(packDirectory, manifest)`

Follows iOS FluidAudio `KokoroAneManager.ensureEnglishPhonemizer`.

- It finds `us_gold.json` (required) and `us_silver.json` (optional) among `manifest.lexicons` by
  file name. With no gold file, or none on disk, it returns null, and the engine stays
  Unavailable, as before.
- It reads the vocabulary. That takes a few KB, and the new `KokoroVocab.symbols` exposes it.
  - The lexicon is loaded as `KokoroLexicon.fromMisaki(gold, silver).filteredTo(symbols)`, which
    is iOS's `LexiconAssetCache.ensureLoaded(allowedTokens:)`.
  - The kept punctuation is `KokoroEnglishPhonemizer.punctuationFromVocab(symbols)`.
- It returns a `KokoroV1EnglishFrontend` and does **not** wait for the lexicon.

### `KokoroV1LexiconCache`: off the main thread, once per pack

- `create` runs where the engine opens. That is the controller's constructor, and the reader
  builds it from the UI. So the lexicon load is handed to a daemon thread as a `FutureTask`.
  KOKORO-G2P measured about 0.5 s and about 180k entries per map on a desktop JVM; a phone will be
  slower.
- The cache is process-wide (`KokoroV1LexiconCache.shared`). The reader and Settings' sample each
  open an engine, and both share one load.
- The cache key is the pack folder, the tag, and the lexicon files' SHA-256 from the verified
  manifest. Reopening the same pack never reads the lexicon again; a new pack does. Only the
  latest pack is held.
- A load that failed is tried again the next time an engine opens.

### `KokoroV1EnglishFrontend`, which implements the engine's `KokoroPhonemizer`

- `awaitReady()` blocks on the lexicon.
  - The controller calls it at the start of each reading, inside the synthesis coroutine with
    `runInterruptible`. So it is off the main thread, outside the engine lock, and Stop cancels it.
  - If the lexicon cannot be read, it throws `KokoroV1FrontendException`. The controller then
    marks itself failed and Unavailable, so Automatic reads with the device's voice, as for a pack
    that will not open (A49 F4).
- `phonemize(text)` calls `KokoroEnglishPhonemizer.phonemize`, which runs the number pass and then
  the phonemizer, as iOS `phonemes(for:)` does.
  - `KokoroG2PException` (blank input, or nothing in it could be resolved) becomes `""`, which
    means "nothing to say": `KokoroUtteranceSplitter` drops the piece.
- `useCorrections(resolved)` swaps the custom lexicon. The phonemizer is rebuilt with
  `withCustomLexicon` only when `resolved.revision` changes. That is the revision token iOS keys
  its phoneme cache on.

`KokoroPhonemizer` (the engine's `fun interface`) gained two methods that do nothing by default,
`useCorrections` and `awaitReady`. Existing fakes and lambdas compile unchanged.

### Fallback (`KokoroV1G2P`)

- When `manifest.g2p` is empty, which is the case for the pack the script builds today, the
  fallback is **null**. `KokoroEnglishPhonemizer` then skips a word that no lexicon tier or
  recovery knows.
- When the pack lists `g2p/` files, the fallback is `MiniBartG2P.phonemes(word)`.
  - The model is opened lazily, on the first unknown word, on the synthesis thread.
  - A model that will not open answers null for every word, so each such word is skipped.
- `KokoroV1G2P.openMiniBart` is where the ONNX `Step` and `Tokenizer` will be built. It returns
  null today, because mini-bart-g2p could not be fetched here (see the TODO).

### Controller changes (`KokoroV1TTSController`)

- It keeps the frontend and a `KokoroPronunciationStore`.
- In `speak`, after the previous job has joined, it resolves the corrections on `Dispatchers.IO`
  and passes them to `useCorrections`. iOS does the same once per playback, with `resolved()` and
  then `setEnglishCustomLexicon`.
- `awaitReady` and `KokoroV1FrontendException` are handled as described above.
- Nothing else changed: the controller still reads `TextChunker` stretches through
  `KokoroV1Synthesizer`.

### What iOS does when its G2P is absent

- iOS always ships its BART G2P in the Core ML pack.
- When a word's G2P returns nil, FluidAudio skips the word. In CI only, FluidAudio's
  `G2PModel.phonemize` also returns nil when the model will not load.
- In the app, a missing G2P model makes `G2PModel.phonemize` **throw** `modelLoadFailed`. That
  error aborts the utterance, and `CoreMLKokoroTTSService` goes `.unavailable`.

So Android's null fallback matches iOS's "nil, so skip the word" path, and the G2P note's
statement holds. It does not match the error path of iOS's app with a damaged pack. See
decision 3.

## Decisions, and how to reverse each

1. **Pronunciation corrections: global, fandom and work are all spoken.** The coordinator made this
   decision.
   - Android keeps its global, fandom and work corrections and passes all three: the controller
     calls `KokoroCustomLexicon.resolve(store, fandom, workID)` with the reader's scope from
     `setPronunciationScope`. That matches Android's sherpa path, which resolves the same three
     layers for its lexicon file.
   - This goes beyond iOS. iOS playback calls `resolved()` with no fandom or work, so it speaks
     global corrections only.
   - It is reported to the owner for a keep-or-drop call.
   - Note for that call: `KokoroTTSController`'s own comment says sherpa v1.13.6's v0.19 frontend
     **ignores** the lexicon file. So today's shipping engine resolves fandom and work corrections
     but may not actually speak them. The v1 engine is the first Android engine that certainly
     speaks them.
   - Reverse: in `KokoroV1TTSController.corrections()`, call
     `KokoroCustomLexicon.resolve(pronunciations)`, with no scope.
2. **The lexicon is built from Misaki's `us_gold`/`us_silver`**, not iOS's `us_lexicon_cache.json`.
   This is decision 3 of KOKORO-G2P, carried over unchanged.
3. **No G2P model means unknown words are skipped**, not that reading stops. Reverse: make
   `KokoroV1G2P.fallback` return a fallback that throws when `manifest.g2p` is empty. The
   controller then logs the error and skips the stretch; to become Unavailable it would also have
   to treat that exception like `KokoroV1FrontendException`.
4. **Blank or unpronounceable stretches are skipped** (`KokoroG2PException` becomes `""`).
   - iOS's `KokoroUtterancePacker` drops empty utterances before G2P. An utterance that is only
     punctuation would throw there and end the reading as unavailable.
   - Android's `TextChunker` does not filter, and a scene break such as `* * *` must not end Read
     Aloud.
   - Reverse: let the exception through in `KokoroV1EnglishFrontend.phonemize`.
5. **The lexicon is loaded on a background thread and waited for at the first reading**, not
   loaded inside `initEngine`. The engine shows Stopped (ready) before the lexicon has loaded, and
   the first reading after launch can start late by the load time.
   - Reverse: call `awaitReady()` at the end of `initEngine`. Do not do that while `initEngine`
     can run on the main thread.
6. **The cache is process-wide and holds one pack**, so about two maps of Misaki entries stay in
   memory while the process lives. Reverse: hold the future in the controller, which means one
   load per engine.
7. **The guessed-words observer is not wired.** `KokoroEnglishPhonemizer` accepts a
   `fallbackObserver`, but Android has no counterpart of iOS's `KokoroGuessedWordStore`. With no
   G2P model, no word is guessed anyway. It can be wired in `KokoroV1Frontend.create` once a
   store exists.
8. **Duplicate `ArpabetToMisaki`**: KOKORO-G2P's copy is kept (see "The merge"). Reverse: none
   needed. Both cannot exist in one package.

## Tests added

`app/src/test/.../reader/speech/kokoro/KokoroV1FrontendTest.kt` has 16 plain JUnit tests. They
use an invented lexicon and vocabulary and a fake `KokoroInference`, with no Misaki data and no
model.

- **End to end:**
  - `textBecomesPhonemesThenIdsThenPcm`: a pack folder with `vocab.json` and `lexicon/us_gold.json`
    / `us_silver.json`, then `KokoroV1Frontend.create`, then `KokoroV1Synthesizer`, then the fake
    model.
  - It checks `Hello, world!` to `həlˈO, wˈɜɹld!` (gold over silver, a POS entry read as
    `DEFAULT`, punctuation glued to its word), then `[0, ids…, 0]` handed to the model, then the
    model's PCM returned.
- **Pack handling:** `silverAnswersWhatGoldLacks`, `aPackWithoutAGoldLexiconHasNoFrontend`,
  `aPackWithoutSilverStillReads`, `blankOrUnpronounceableTextIsNothingToSay`.
- **Fallback:**
  - `withoutG2PFilesAnUnknownWordIsSkipped`, which also covers the vocabulary filter removing an
    entry. It mirrors the "no G2P" cases of iOS/FluidAudio `KokoroAneEnglishPhonemizerTests`.
  - `aPackListingG2PFilesUsesMiniBartForUnknownWords`: a fake MiniBartG2P, opened lazily.
  - `aG2PModelThatWillNotOpenSkipsTheWord` and `theShippedBuildHasNoMiniBartRunnerYet`.
- **Loading:**
  - `theLexiconIsNotReadOnTheThreadThatOpensTheEngine`: the load is handed off and has not run
    when `create` returns.
  - `theLexiconLoadsOncePerInstalledPack`, `twoEnginesOnOnePackShareOneLoad`, and
    `aLexiconThatWillNotLoadMakesTheFrontendUnavailableAndIsTriedAgain`.
- **Corrections, from Android's pronunciation settings file to the phonemizer:**
  - `correctionsFromThePronunciationSettingsReachThePhonemizer` (global, fandom and work, with
    work winning). It mirrors iOS `KokoroPronunciationStoreTests.layersMergeWithWorkWinning`.
  - `anotherWorkOrFandomKeepsOnlyItsOwnCorrections`.
  - `anEditedCorrectionIsSpokenOnTheNextReading`, which mirrors iOS
    `KokoroPronunciationStoreTests.revisionChangesWhenAValueChanges`. It also checks that an
    unchanged revision is not rebuilt.

Also:

- The v1 variant's first CI run showed that two existing tests asserted the sherpa pack's wording,
  which a v1 build does not show: `ReaderSpeechSettingsSheetTest.displayIncludesTheSharedSpeechControlsPackStatusAndSwitchLabels`
  and `SettingsListeningPageTest`'s download flow.
  - `ListeningSpeechSettings.kt` now has internal accessors, `packDisclosure`, `packConfirmTitle`,
    `packConfirmMessage` and `packSizeLabel`, which choose by `KokoroEngineSwitch.v1Enabled`.
  - The UI and those tests both read them. The default build shows exactly the same text.
- `KokoroEngineSwitchTest.theV1BuildUsesTheOnnxEngineAndItsPack` runs only in the v1 variant
  (`assumeTrue(BuildConfig.KOKORO_V1)`).
- `MiniBartG2PTest` was adjusted as described under "The merge".

The controller's own wiring (the `speak` order, `runInterruptible`, Unavailable on a broken
lexicon) has no unit test. It needs `AudioTrack`, and the engine package had no Robolectric harness
for the controller either.

Locally, the whole `reader/speech/kokoro` package and its tests were compiled in a scratch JVM
project outside the repo, against the real `KokoroPronunciationStore` and `TextChunker`. The
controller, worker, switch and ONNX Runtime runner were left out because they need Android. Result:
219 of 219 tests passed, 16 of them new. `sh android/Scripts/check-invariants.sh` passes.

## CI for both variants

`.github/workflows/android.yml` now has a second job, `kokoro-v1` ("Kokoro v1.0 variant (build and
unit tests)"). The default job and its `./gradlew build` step are unchanged.

- The new job's steps are checkout, JDK 21, setup-gradle, then `Scripts/fetch-sherpa-onnx.sh`,
  because the v1 build compiles against the sherpa classes jar that script extracts. Then it runs
  `./gradlew :app:assembleDebug :app:testDebugUnitTest -Pkudos.kokoroV1=true --continue`.
- It uploads its debug unit-test reports as a separate artifact, `android-reports-kokoro-v1`.

**Why a job, not a second step.** The coordinator asked for a second step, and the first two runs
did that. A step after `./gradlew build`, in the same job, has the right `if: !cancelled()` so it
runs even when the default build fails. But in both runs (49455013996 and 49459416684) the v1 test
JVM ran out of heap (`OutOfMemoryError` in `ManifestRound4Test`, `ManifestRound5Test`,
`ReaderSelectionActionModeCallbackTest` and others):

- the first run stopped after 3,026 tests;
- the second hung until the 60-minute job timeout.

In its own job on a fresh runner, the same commit's v1 tests completed: 4,398 tests, failing only
the known timeout flakes. So the OOM came from running after the full default build on the same
runner, not from the v1 code. Gradle's default 512 MB test heap is close to the limit for this
suite. That is worth knowing beyond this package.

**Run time cost.**

- The v1 job takes about 15 minutes wall time: about 8 minutes for setup and compile, about
  5 minutes for 4,398 unit tests.
- It runs in parallel with the default job, which takes 14 to 21 minutes. So a push's wall time
  does not grow, but it costs about 15 more runner minutes.
- As a second step it had added about 9 minutes of wall time when it finished.

## Notices to add when the v1 build ships

The notices file lives on `claude/android-parity-notices`
(`android/app/src/main/res/raw/third_party_notices.txt`). Each numbered entry there must also have a
row in About › Open-Source Components, in the same order, or `ThirdPartyNoticesTest` fails.

### Changes needed as soon as the two branches meet

Once this branch and the notices branch are merged, `ThirdPartyNoticesTest` reads
`app/build.gradle.kts` as text, so it sees the v1 lines **in both variants**:

- `everyShippedCatalogDependencyHasANoticesEntryAtItsPinnedVersion` needs the exact line
  `Maven: com.microsoft.onnxruntime:onnxruntime-android:1.32.0`, because the file contains
  `implementation(libs.onnxruntime.android)`.
- `everyVendoredLibraryHasANoticesEntry` needs
  `Vendored: android/app/libs/sherpa-onnx-1.13.6-classes.jar`.

### The entries

1. **ONNX Runtime**: change the existing entry 21.
   - Add `Maven: com.microsoft.onnxruntime:onnxruntime-android:1.32.0`.
   - Reword "Inside the sherpa-onnx AAR as libonnxruntime.so." to say that the default build
     carries it inside the sherpa-onnx AAR, and the Kokoro v1.0 build carries it as
     onnxruntime-android 1.32.0 (MIT; the POM `<licenses>` says MIT).
   - Keep Microsoft's MIT text and "Copyright (c) Microsoft Corporation".
2. **sherpa-onnx**: add `Vendored: android/app/libs/sherpa-onnx-1.13.6-classes.jar (compile-only in
   the Kokoro v1.0 build, not packaged)` under the existing entry, or a line the test accepts
   verbatim. The test compares the trimmed line exactly, so it must read
   `Vendored: android/app/libs/sherpa-onnx-1.13.6-classes.jar`, with any note on the next line.
3. **Kokoro TTS voices** (entry 23, Apache-2.0, "Copyright hexgrad (Kokoro-82M)"): add that the
   v1.0 build downloads Kokoro-82M **v1.0** weights. That is kokoro-onnx's int8 export with 28
   English voices, in the pack `kokoro-v1_0-onnx-en` from this repo's GitHub Releases, carrying
   hexgrad/kokoro's LICENSE at `dfb907a0`. The text is under Appendix A.
4. **kokoro-onnx** (new entry):
   - `https://github.com/thewh1teagle/kokoro-onnx`
   - "Downloaded on request, not in the APK: the Kokoro v1.0 ONNX export (`kokoro-v1.0.int8.onnx`,
     release model-files-v1.0) and its phoneme vocabulary (config.json at `3596b267`)."
   - `License: MIT`, `Copyright (c) 2025 github.com/thewh1teagle`, then the full MIT text, which
     is also in the pack's `licenses/`.
5. **Misaki** (new entry):
   - `https://github.com/hexgrad/misaki`
   - "Downloaded on request, not in the APK: the American English lexicons us_gold.json and
     us_silver.json (commit `fba12365`). The Kokoro v1.0 English frontend's rules (stemmers,
     `the`/`to` sandhi) are ported from Misaki through FluidAudio."
   - `License: Apache-2.0`, "Copyright hexgrad". The LICENSE file names no holder; hexgrad is the
     repository owner. The text is under Appendix A.
6. **FluidAudio** (new entry, iOS already credits it):
   - `https://github.com/FluidInference/FluidAudio`
   - "Kudos for Android's Kokoro v1.0 English frontend (reader/speech/kokoro) is ported from
     FluidAudio 0.15.6's KokoroAneEnglishPhonemizer, EnglishInitialisms and EnglishTextNormalizer,
     with Kudos's own patches."
   - `License: Apache-2.0`, "Copyright Fluid Inference contributors", as in iOS's
     `Legal/ThirdPartyNotices.txt`. The text is under Appendix A.
7. **When sherpa-onnx is removed**: delete entry 22 (eSpeak NG, GPL-3.0) and, if nothing else
   needs it, Appendix B. Delete the sherpa-onnx entry and its jar line, and the
   `sherpa-onnx`/eSpeak parts of entry 23. Do not do any of this before then: the default build
   still ships eSpeak NG.
8. **mini-bart-g2p** (`cisco-ai/mini-bart-g2p`): add an entry only after a person has checked its
   licence and it is in the pack.

## What a person must still do

1. **Publish the pack.** This is the owner's step, exactly as KOKORO-ENGINE.md describes:
   `sh android/Scripts/build-kokoro-v1-pack.sh`, confirm the SHA-256 and size, then
   `gh release create kokoro-v1_0-onnx-en-1 …`. The join changes nothing in the pack.
2. **mini-bart-g2p.**
   - Fetch the ONNX export and tokenizer from Hugging Face. That is blocked here.
   - Check the licence of the weights and of their training data.
   - Record the real graph input and output names.
   - Implement `MiniBartG2P.Step` on ONNX Runtime and `MiniBartG2P.Tokenizer`, and build them in
     `KokoroV1G2P.openMiniBart`.
   - Pack the files with `KOKORO_G2P_DIR` under a new tag (`…-en-2`) and update the four
     constants.
   - Until then, unknown words, mostly names, are skipped.
3. **Decide on decision 1** (fandom and work corrections, keep or drop).
4. **Merge the notices** listed above when this branch and `claude/android-parity-notices` meet.

## What only a real phone can check

- **Lexicon load time and memory:** `fromMisaki` plus `filteredTo` on the real files, on a
  mid-range phone. This is the delay before the first reading after launch, and the resident cost
  of the two maps beside the 92 MB model.
- **Real-prose output:** that it sounds right, with numbers, names and possessives, against iOS
  on the same text. Skipped unknown words will be audible as gaps until mini-bart-g2p is in.
- **The engine checks KOKORO-ENGINE lists:** real-time factor, underruns, the download, 16 KB
  pages and armeabi-v7a.
- **Corrections:** an edited correction is heard on the next reading, a fandom or work correction
  is heard only in that fandom or work, and a malformed corrections file reads as no corrections.

## CI

The final code commit is `a4d67d5c`. Its run, **49467788561**, took three attempts. In every
attempt, the failures were in the base or in the CI environment, not in this package's code.

| Attempt | `kokoro-v1` job | Default job |
|---|---|---|
| 1 | 4,398 tests, 2 failed: known flakes `CoverArtBackupTest`, `ReadingLogServiceTest` | Maven 429 on a Robolectric artifact |
| 2 | Maven 429 on a Robolectric artifact | 4,398 tests, 4 failed: known flakes; `packageRelease` failed; lint |
| 3 | **Success.** `BUILD SUCCESSFUL`, every unit test passed | 4,398 tests, 4 failed; `packageRelease` passed; lint |

**The default job in attempt 3 had four failures:**
- one known timeout flake, in `LibraryHistoryScreenTest`;
- three `OutOfMemoryError`s, in `EmbeddedWorkCoverImageTest` (two) and `PickedDocumentReaderTest`.

Those three tests allocate buffers near their byte caps. They passed in the other default runs and
in the `kokoro-v1` job. This package's tests use their own lexicon caches, so no lexicon stays in
the test JVM. This is the same heap pressure as the OOM described above.

**Lint** fails with the base's 19 errors in every run, the first in `support/ShakeDetector.kt`.

**The default job's `:app:packageRelease` failed in 2 of 5 runs.** These were 49455013996 and
attempt 2 of 49467788561. Both times it failed in `IncrementalSplitterRunnable`, with no message.
It did not fail on the engine branch run (49445342039) or the G2P branch run (49442113215).
- This package changes no packaging, signing or resource configuration.
- The failure is intermittent on the same commit.

So it looks environmental, but the cause is not known. Someone with the build reports should
check it. Artifact downloads are blocked here.

