# READ-15 — eSpeak NG in Android Read Aloud: finding, options, recommendation

Research only. No production code changed. This note answers the licence half of
READ-15 (what the sherpa-onnx AAR and the Kokoro pack carry) and the frontend
question READ-8 waits on. The About and notices half of READ-15 is unchanged and
still open.

## Recommendation

1. **Now: option (d).** Remove sherpa-onnx and the Kokoro pack download from Android, and read aloud
   with the platform `TextToSpeech` voice only (Android already falls back to it). This is the only
   option that meets the permissive-only rule straight away. It is size S.
2. **Next: option (b), as a new package that also covers READ-8.** Bring Kokoro back without eSpeak
   NG:
   - run the Kokoro v1.0 ONNX model through `onnxruntime-android` (MIT);
   - phonemize with a Kotlin port of the English frontend iOS already uses on iOS 27 (Misaki lexicon
     first, then a small permissive neural G2P for out-of-vocabulary words);
   - serve the 28 English voices from a Kudos-hosted pack with no `espeak-ng-data`.

   This matches iOS's primary engine better than Android does today, and makes pronunciation
   corrections audible.
3. **Not recommended:** (a) a sherpa-onnx fork with eSpeak removed. There is no upstream switch, so it
   means a permanent native fork, and words outside the lexicon would still need a second G2P.
   (c) "English voices only" is not a fix by itself, because English goes through eSpeak too.
4. **Owner decision needed.** Kudos is AGPL-3.0, so keeping eSpeak NG with a notice would be *legal*.
   GPL-3.0 code may be combined with AGPL-3.0 code (GPL-3 §13). It breaks the owner's Android rule,
   though, and is not recommended. Whatever the choice, iOS's notices need an eSpeak NG entry (see
   "iOS").

## Finding: confirmed, with one correction

Claim checked: "sherpa-onnx 1.13.6 AAR statically links eSpeak NG (GPL-3.0-or-later) into
`libsherpa-onnx-jni.so` and `libsherpa-onnx-c-api.so`".

**Confirmed for all four ABIs.** Steps:
- The AAR was fetched from the URL in `android/Scripts/fetch-sherpa-onnx.sh`. Its SHA-256 matched
  the pin (`0012d9a2…1698`).
- `strings` was run on each `.so` in `jni/<abi>/`.

| Library (arm64-v8a size) | eSpeak NG engine strings | Dynamic deps |
|---|---|---|
| `libsherpa-onnx-jni.so` (4.76 MB) | yes | `libandroid liblog libonnxruntime libm libdl libc` |
| `libsherpa-onnx-c-api.so` (4.45 MB) | yes | same |
| `libsherpa-onnx-cxx-api.so` (0.44 MB) | no (links `libsherpa-onnx-c-api.so`) | c-api + the above |
| `libonnxruntime.so` (21.7 MB, ORT 1.27.1) | no | system only |

The strings found are eSpeak NG internals, not config text, for example:
- the dictionary loader's `Bad rules data in '%s_dict' at 0x%x (%c)`;
- `Unknown phoneme table: '%s'`;
- the data file names `phondata`, `phonindex` and `intonations`;
- the MBROLA loader messages.

They appear in the jni and c-api libraries for arm64-v8a, armeabi-v7a, x86 and x86_64. There is no
`NEEDED` entry for any espeak library, so the code is linked statically. The symbols are stripped,
so `nm` shows nothing.

The source agrees (sherpa-onnx tag `v1.13.6`):
- `CMakeLists.txt`: `if(SHERPA_ONNX_ENABLE_TTS) include(espeak-ng-for-piper) … include(piper-phonemize)`.
- `cmake/espeak-ng-for-piper.cmake` builds eSpeak NG from the `csukuangfj/espeak-ng` fork with
  `BUILD_SHARED_LIBS OFF`. This is static.
- `sherpa-onnx/csrc/CMakeLists.txt` puts `target_link_libraries(sherpa-onnx-core piper_phonemize)`
  under the same switch.
- eSpeak NG's own README says: "released under the GPL version 3 or later". `ucd-tools` comes in the
  same build.

**Correction: the downloaded pack carries eSpeak NG data too.**
- `kokoro-int8-en-v0_19.tar.bz2` is 103,248,205 bytes, not the "45 MB" in an `AutomaticTTSService`
  comment.
- It holds `model.int8.onnx` (134 MB), `voices.bin` (11 English voices), `tokens.txt`, an Apache-2.0
  `LICENSE` and `espeak-ng-data/`.
- `espeak-ng-data/` is 390 files and 18.0 MB: compiled `*_dict` files, `phondata`, `phonindex` and so
  on. These are eSpeak NG's GPL-3.0+ data.
- `TTSDownloadWorker.isModelDownloaded` *requires* that directory to exist.

**What eSpeak does for Kudos today.**
- `TTSDownloadWorker.MODEL_URL` is the v0.19 English pack. Its model metadata version is 1.
- For that version, `OfflineTtsKokoroImpl::InitFrontend` always builds `PiperPhonemizeLexicon`, which
  is **eSpeak for every word**.
- The `lexicon` field is not read. That is why the Android code comment says corrections are
  ignored (READ-8).
- So eSpeak is not an optional extra: on Android it phonemizes all Kokoro speech.

## Can sherpa-onnx be built without eSpeak? (option a)

**There is no upstream option that keeps TTS and drops eSpeak.**
- The only switch is `SHERPA_ONNX_ENABLE_TTS` (default `ON`). Setting it `OFF` removes *every* TTS
  engine: Kokoro, Kitten, Matcha, VITS, ZipVoice, Pocket and Supertonic. Upstream's own
  `build-ios-no-tts.sh` is exactly that.
- With TTS on, eSpeak is used by the frontends of all of these:
  - `kokoro-multi-lang-lexicon.cc` and `piper-phonemize-lexicon.cc` (Kokoro);
  - `matcha-tts-lexicon.cc` (Matcha);
  - the Kitten and VITS impls.
- So no choice of model makes the *binary* eSpeak-free.
- Lexicon-based models do avoid eSpeak *at run time*: Matcha zh, VITS with a `lexicon.txt`, and
  Kokoro v1.x when every word is in its lexicon. The library still links eSpeak.

**What a fork would take.** Patch out `InitEspeak`, `CallPhonemizeEspeak` and `PiperPhonemizeLexicon`,
drop `piper_phonemize`, and build the AAR ourselves (NDK plus ORT) for four ABIs on every bump. Then:
- Kokoro v1.x (`KokoroMultiLangLexicon`) would read `lexicon-us-en.txt`, and READ-8 corrections
  would be heard.
- **Words outside the lexicon would be dropped.** Upstream falls back to eSpeak there
  (`ConvertNonChineseToTokenIDs`), and the API takes no phoneme input. Any word missing from the
  lexicon would go silent: fandom names, made-up words, keysmashes.
- Avoiding that needs a second G2P that writes words into the lexicon file, plus an engine reload.
  The reload is the pattern `KokoroTTSController.speak` already uses, and it takes seconds.

Effort L to XL, plus a native fork to maintain forever. Not recommended: option (b) gets the same
result with a maintained upstream runtime and no fork.

## Option (b): a permissive phonemizer for Kokoro

### How iOS already does it

On iOS 27+, iOS's primary engine is `CoreMLKokoroTTSService`, which is FluidAudio, Apache-2.0. It is
**already free of eSpeak**:
- `KokoroAneEnglishPhonemizer` (FluidAudio, with Kudos patches in `Scripts/fluidaudio-kudos.patch`)
  looks words up in this order: custom lexicon, then the Misaki gold/silver lexicon
  (`us_lexicon_cache.json`), then Misaki's stemming for `-s`, `-ed`, `-ing` and possessives, then
  initialisms and compounds, and only then a BART G2P Core ML model (`G2PEncoder`/`G2PDecoder`).
- `Scripts/pack-kokoro-ane-github-release.sh` packs no `espeak-ng-data`.
- The voices are the 28 English Kokoro **v1.0** voices (`af_*`, `am_*`, `bf_*`, `bm_*`).
- iOS keeps the sherpa v0.19 pack, with its eSpeak, only for iOS 26.x and for repeated Core ML
  crashes (`docs/TTS_KOKORO_ARCHITECTURE.md`).

**The model has to change.** Kokoro v0.19 was trained on eSpeak phonemes: its sherpa frontend is
eSpeak-only. Kokoro v1.0 was trained on Misaki phonemes, and Misaki says it is "designed for Kokoro
models". So a Misaki-style frontend means moving Android to the v1.0 weights, as iOS did.

### Candidates

| Component | Licence (checked) | Notes |
|---|---|---|
| Misaki (`hexgrad/misaki`) code and `misaki/data` | Apache-2.0 (repo `LICENSE`, PyPI classifier) | English lexicons at commit `fba1236`: `us_gold` 90,201 entries, `us_silver` 93,361, `gb_gold` 87,352, `gb_silver` 109,766. About 12.6 MB of JSON. The README does not say where the data came from; it ships under the repo's Apache-2.0. Python's optional `en` extras pull in `phonemizer-fork`/`espeakng-loader` (GPL, fallback only) and `num2words` (LGPL-2.1). A Kotlin port needs neither: use `fallback=None` semantics and write our own number reader. |
| Misaki's other languages | mixed | `ja` (pyopenjtalk, unidic) and `zh` (jieba, pypinyin) are permissive but large, and Python-only. Kokoro's es/fr/it/pt/hi voices use eSpeak upstream. |
| CMUdict | BSD-2-Clause-style (CMU) | About 126k words in ARPABET. The usual training source for permissive G2P models. |
| `cisco-ai/mini-bart-g2p` | Apache-2.0 (model card) | About 4.05M-parameter BART, one word at a time. Trained on CMUdict and LibriSpeech alignments. Outputs ARPABET with stress digits, so it needs an ARPABET-to-Misaki map. Tagged ONNX. **Best OOV fallback candidate:** tiny, and the same kind of model as iOS's. |
| DeepPhonemizer (`as-ideas`) and `en_us_cmudict_forward` / `en_us_cmudict_ipa_forward` | MIT code; checkpoints trained on CMUdict / cmudict-ipa | A forward transformer. A LiteRT conversion (`litert-community/Kokoro-G2P-en-US`, MIT) is about 51 MB fp32 and is offered as a Kokoro OOV fallback. The second choice: bigger, and IPA or ARPABET still needs mapping to Misaki's shorthand. |
| OpenPhonemizer (`NeuralVox`) | BSD-3-Clause-Clear code; "model weights may be licensed under different licenses" | Trained to *imitate eSpeak*: its dataset is eSpeak output. Unmaintained (the README points to a successor). Python and torch, plus LGPL `num2words`. **Avoid.** |
| gruut (`rhasspy`) | MIT | Lexicon plus CRF G2P, Python-only (`python-crfsuite`, `num2words` LGPL). The phone set is not Misaki's. Not a fit for Kokoro v1.0 on Android. |
| FluidAudio BART G2P and `us_lexicon_cache.json` (what iOS uses) | FluidAudio repo Apache-2.0; **model and cache licence not established** | The Hugging Face model card could not be read from this environment. FluidAudio's own doc says the cache's "upstream release revision was not established". Android should not copy these files until their licence is checked. Build the lexicon from Misaki's own JSON instead. |
| `kokorog2p` (PyPI) | Apache-2.0 | eSpeak is optional; it has an eSpeak-free Goruut fallback. Python-only, and its lexicon data comes from a separate Lexphon install. Useful as a reference only. |
| `onnxruntime-android` (Maven Central `com.microsoft.onnxruntime`) | MIT | Runs Kokoro and the G2P model. Latest 1.32.0. In 1.22.0, `libonnxruntime.so` is 18.2 MB on arm64, 13.2 MB on v7a, 21.5 MB on x86 and 21.9 MB on x86_64, plus about 0.1 MB of JNI each. |
| Kokoro-82M v1.0 weights and voices | Apache-2.0 (`hexgrad/Kokoro-82M`) | ONNX int8: `kokoro-v1.0.int8.onnx` is 92,361,271 bytes (kokoro-onnx release, MIT repo). The 28 English voices are about 14.6 MB (28 × 522,240 bytes). |

### Licence chain for (b)

Every item is permissive:
- ORT: MIT.
- Kokoro v1.0 weights and voices: Apache-2.0.
- Misaki lexicon data and the rules we port: Apache-2.0.
- mini-bart-g2p: Apache-2.0, trained on CMUdict (BSD-style) and LibriSpeech alignments.
- Kudos's own port of its iOS frontend patches.

No GPL code is linked or downloaded. No LGPL `num2words`.

Two items still need a check by a person: the provenance of Misaki's lexicon data, and mini-bart's
LibriSpeech alignment set. Both are published as permissive. Neither is GPL-derived as far as the
cards show.

### Voices that survive

All 28 English Kokoro v1.0 voices, which is the same set as iOS's Core ML pack. Android's current 11
v0.19 voices are replaced:
- 10 of them have a v1.0 voice with the same name (`af_bella`, `af_nicole`, `af_sarah`, `af_sky`,
  `am_adam`, `am_michael`, `bf_emma`, `bf_isabella`, `bm_george`, `bm_lewis`);
- the blended `af` voice has none (nearest: `af_heart`, iOS's default).

Android stores `speechVoiceIdentifier` as the sherpa speaker *index* ("0"–"10"), so the switch needs a
one-time mapping from index to name.

Non-English Kokoro voices are not offered on either platform today.

### Effort and size

**Effort: L, in three parts.**
- Engine runner (ORT session, style row by token count, 24 kHz float PCM into the existing
  `AudioTrack` path): M.
- Frontend port:
  - mirror `KokoroAneEnglishPhonemizer` plus the Kudos patches;
  - mirror the iOS tests (`KokoroAneEnglishPhonemizerTests`, `…WeakFormTests`, `…PossessiveTests`,
    `…StemmerTests`, `KokoroInlinePronunciationTests`);
  - add an ARPABET-to-Misaki map for the fallback;
  - the size is M to L.
- Pack and download:
  - mirror `KokoroGitHubPack`: a SHA-pinned zip on this repo's GitHub Releases, as iOS does, and
    never Hugging Face;
  - adapt `TTSDownloadWorker` and `VoicePackState`;
  - the size is M.

READ-8 can then be closed in the same work: corrections go into the custom lexicon, which comes
first in the lookup order.

**APK size: smaller.** There is no `abiFilters`, so a universal APK carries every ABI.
- The sherpa natives total 125.5 MB:
  - 31.3 MB arm64-v8a;
  - 21.9 MB armeabi-v7a;
  - 36.7 MB x86;
  - 35.5 MB x86_64.
- ORT 1.22 totals 75.2 MB.
- So the APK loses about 50 MB uncompressed, and about 13 MB per ABI in an App Bundle split.

**Download: about the same as today.**
- Estimate about 110 MB unpacked, about 100 MB zipped:
  - v1.0 int8 model, 92 MB;
  - English voices, 14.6 MB;
  - lexicon, a few MB compressed;
  - mini-bart ONNX, about 16 MB fp32 or 5 MB int8.
- Today it is 103 MB zipped and about 158 MB on disk.
- This is an estimate; it was not built.

**Risks.**
- Real-time speed of v1.0 int8 on mid-range phones under ORT CPU: needs a phone.
- How good the ARPABET-to-Misaki mapping is for stress and reduced vowels.
- The Misaki stemming and weak-form rules are subtle. Port them from the iOS code and tests, not from
  memory.

## Option (c): keep Kokoro, drop non-English voices

**Not a solution by itself.**
- Android is already English-only: the 11 v0.19 voices.
- With v0.19, English *is* eSpeak.
- With sherpa's v1.x multi-lang packs, English uses `lexicon-us-en.txt` but falls back to eSpeak for
  any word not in it, and the binary links eSpeak anyway. The packs are `kokoro-int8-multi-lang-v1_0`
  at 132 MB with 54 voices, and `v1_1` at 147 MB. They ship `espeak-ng-data` plus `lexicon-us-en.txt`
  and `lexicon-zh.txt`.

Dropping non-English voices is only a *consequence* of (b): es, fr, it, pt-br and hi Kokoro voices
depend on eSpeak upstream. It is not a route of its own.

## Option (d): platform `TextToSpeech` only

- **Licence chain:** none. It is part of the platform.
- **What survives:** every language the device's TTS engine has. No Kokoro voices.
- **Effort: S.**
  - Delete the AAR line in `app/build.gradle.kts`, `Scripts/fetch-sherpa-onnx.sh` and the CI step in
    `.github/workflows/android.yml`.
  - Delete `KokoroTTSController` and `TTSDownloadWorker`, and the pack, engine and pronunciation rows.
  - Keep the stored settings readable, and leave unused keys alone.
  - Delete `filesDir/tts_models/kokoro-int8-en-v0_19` once (about 158 MB) for people who downloaded
    it.
  - `AutomaticTTSService` already falls back to `SystemTTSService`.
  - Keep the `KokoroPronunciationStore` JSON and backup fields, so iOS data still round-trips
    (`docs/DATA_AND_PERSISTENCE_INVARIANTS.md`).
- **APK:** about 125 MB uncompressed lighter (universal), about 31 MB on arm64. No 103 MB download.
- **Parity cost:** Android loses neural voices that iOS has. Option (b) restores them.

## iOS

**Legally fine today.** Kudos is AGPL-3.0, and eSpeak NG is GPL-3.0+, so combining them is allowed.
The owner's permissive-only rule is Android-only.

**What iOS ships with eSpeak.** On iOS 26.x, and after Core ML crashes, iOS uses the same sherpa-onnx
1.13.6. This is from the SwiftPM binary `sherpa-onnx-v1.13.6-ios-static.xcframework`. Upstream
`build-ios.sh` merges `libpiper_phonemize.a libespeak-ng.a` into it. iOS also downloads the same
v0.19 pack with `espeak-ng-data`.

**Notices fixes for READ-15's notices part** (written here, since this package does not edit iOS
code):
- `Legal/ThirdPartyNotices.txt` has no eSpeak NG entry. Add one: GPL-3.0-or-later, statically linked
  through sherpa-onnx, and its data downloaded with the voice pack.
- The header and line 561 call Kudos "GPL-3.0". `LICENSE` is AGPL-3.0, so correct them.
- The sherpa-onnx entry should say it bundles eSpeak NG and piper-phonemize (MIT).

**Could iOS follow?** Yes, and cheaply:
- iOS 27+ already does (b) through FluidAudio.
- To drop eSpeak on iOS too, iOS 26 could do one of two things:
  - (d) use `AVSpeechSynthesizer` on 26.x;
  - (b) run the same Kokoro v1.0 ONNX through `onnxruntime-libs`, which is already a dependency (MIT),
    with FluidAudio's phonemizer.
- Either way, `sherpa-onnx` and the v0.19 pack go.
- Not required by the iOS licence; an owner choice.

## What was not checked

- **Hugging Face could not be reached from this environment**, so these were not read:
  - FluidInference's G2P and lexicon-cache licence;
  - `hexgrad/Kokoro-82M`'s card;
  - mini-bart-g2p's ONNX files.
  The mini-bart and LiteRT facts come from their model cards as read through a web fetch.
- Where Misaki's lexicon data came from beyond its Apache-2.0 repo licence.
- Kokoro v1.0 int8 speed and quality on a real Android phone. Needs a person and a phone.
- ORT 1.32 native sizes (1.22 was measured).

## Sources

- sherpa-onnx `v1.13.6`: `CMakeLists.txt`, `cmake/espeak-ng-for-piper.cmake`,
  `sherpa-onnx/csrc/{CMakeLists.txt, offline-tts-kokoro-impl.h, kokoro-multi-lang-lexicon.cc}`,
  `build-ios.sh`, `build-ios-no-tts.sh`, `Package.swift` (github.com/k2-fsa/sherpa-onnx).
- The AAR and `kokoro-int8-en-v0_19.tar.bz2` from sherpa-onnx GitHub releases, inspected locally and
  not committed.
- Pack sizes come from GitHub release `Content-Length`:
  - `kokoro-int8-multi-lang-v1_0` is 132,353,410 bytes;
  - `kokoro-int8-multi-lang-v1_1` is 147,052,523 bytes;
  - `kokoro-onnx` `model-files-v1.0` has `kokoro-v1.0.int8.onnx` at 92,361,271 bytes and
    `voices-v1.0.bin` at 28,214,398 bytes.
- sherpa-onnx docs: `k2-fsa.github.io/sherpa/onnx/tts/all/Chinese-English/kokoro-multi-lang-v1_0.html`.
- Licences from each repo's `LICENSE` and README:
  - eSpeak NG (GPL-3.0+);
  - misaki (Apache-2.0);
  - gruut (MIT);
  - OpenPhonemizer (BSD-3-Clause-Clear);
  - DeepPhonemizer (MIT);
  - cmudict (BSD-style);
  - FluidAudio (Apache-2.0);
  - kokoro-onnx (MIT);
  - piper-phonemize (MIT; it links eSpeak NG).
- Model cards: `cisco-ai/mini-bart-g2p` (Apache-2.0) and `litert-community/Kokoro-G2P-en-US` (MIT).
- PyPI `kokorog2p` (Apache-2.0).
- Maven Central `com.microsoft.onnxruntime:onnxruntime-android` (MIT; 1.22.0 AAR measured).
- Kudos:
  - `android/Scripts/fetch-sherpa-onnx.sh`;
  - `reader/speech/{TTSDownloadWorker,KokoroTTSController,AutomaticTTSService}.kt`;
  - iOS `Features/ReaderReadium/{KokoroAneEnglishFrontend,KokoroModelConfiguration}.swift`;
  - `Scripts/pack-kokoro-ane-github-release.sh`;
  - `Scripts/fluidaudio-kudos.patch`;
  - `docs/TTS_KOKORO_ARCHITECTURE.md`;
  - `Legal/ThirdPartyNotices.txt`.

## CI

Docs only: this branch touches nothing under `android/`, so the Android workflow does not run.
