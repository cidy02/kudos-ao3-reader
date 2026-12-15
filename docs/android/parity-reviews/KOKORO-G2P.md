# KOKORO-G2P — eSpeak-free English frontend for Kokoro v1.0 (Android)

Part of the path the owner chose on 2026-12-15 (READ-15, option (b)): replace sherpa-onnx and
eSpeak NG (GPL) with Kokoro v1.0 on ONNX Runtime and a permissive frontend. This package is the
**frontend only**: English text to Misaki phonemes. KOKORO-ENGINE (another branch) builds the ONNX
runner, the pack and the download, and an adapter joins the two later.

Nothing is wired into playback. The shipping sherpa path (`KokoroTTSController`,
`AutomaticTTSService`) is unchanged, and no new dependency is added.

## What was added

All under `android/app/src/main/java/io/github/cidy02/kudos/reader/speech/kokoro/`:

| File | What it is | iOS source followed |
|---|---|---|
| `KokoroEnglishPhonemizer.kt` | The frontend. Lookup order, fanfic recoveries, stemmers, initialisms, compounds, `the`/`to` sandhi, word splitter, punctuation. | FluidAudio 0.15.6 (`4dbf4f9f`) `KokoroAneEnglishPhonemizer.swift` **with** `Scripts/fluidaudio-kudos.patch` applied (patches 5–7); `KokoroAneManager.phonemes(for:)` for the order "number pass, then phonemize" |
| `KokoroEnglishInitialisms.kt` | `AI`/`US` letter-name overrides; 2–5 letter all-caps spelling. | FluidAudio `TTS/Shared/EnglishInitialisms.swift` |
| `KokoroEnglishTextNormalizer.kt` | Number reader: cardinals, ordinals, decimals, leading zeros, 12-hour times, decades, years. Own code, no number library. | FluidAudio `TTS/Shared/EnglishTextNormalizer.swift`, the used parts of `SSML/SayAsInterpreter.swift`, and Foundation `.spellOut` (`en_US_POSIX`) for cardinal words |
| `KokoroLexicon.kt` | Misaki `us_gold.json` / `us_silver.json` loader (File or InputStream), vocab filter. | Misaki `Lexicon` (`misaki/en.py`); iOS's `LexiconAssetCache` for the two-map shape and vocab filter |
| `KokoroG2PFallback.kt` | `fun interface` for the OOV model. | The `fallback:` closure of `phonemize` |
| `ArpabetToMisaki.kt` | ARPABET (mini-bart-g2p output) to Misaki. | Android only; Misaki `EN_PHONES.md` |
| `KokoroCustomLexicon.kt` | Pronunciation corrections to the custom lexicon, with iOS's revision token. | `KokoroPronunciationStore.resolved()`, `CoreMLKokoroTTSService` (`setEnglishCustomLexicon`) |
| `KokoroRespelling.kt` | `her-MY-oh-nee` to IPA through the frontend. Not called yet. | `KokoroRespelling.swift` |
| `KokoroText.kt` | Swift `Character` semantics (grapheme counts, `isLetter`, `isWhitespace`, trimming). | — |

`KokoroInlinePronunciation` (the `[word](/ipa/)` paste format) already existed on Android in
`reader/speech/KokoroPronunciationStore.kt`; it is a paste format on iOS too, never read out of
work text, so it is not part of the phonemizer. This package only adds the iOS cases its old test
did not cover.

## Interface for the engine package

```kotlin
package io.github.cidy02.kudos.reader.speech.kokoro

fun interface KokoroG2PFallback { fun phonemes(word: String): String? }

class KokoroEnglishPhonemizer(
    val lexicon: KokoroLexicon,
    val fallback: KokoroG2PFallback?,
    val customLexicon: Map<String, String> = emptyMap(),   // corrections, exact spelling
    val allowedPunctuation: Set<String> = emptySet(),        // from the model vocab
    textNormalizer: (String) -> String = KokoroEnglishTextNormalizer::normalize,
    fallbackObserver: ((String) -> Unit)? = null             // words sent to the fallback
) {
    fun phonemize(text: String): String          // number pass + phonemizer (iOS phonemes(for:))
    fun phonemizeWords(text: String): String     // phonemizer only (iOS KokoroAneEnglishPhonemizer.phonemize)
    fun withCustomLexicon(entries: Map<String, String>): KokoroEnglishPhonemizer
    companion object { fun punctuationFromVocab(vocabKeys: Collection<String>): Set<String> }
}
class KokoroG2PException(message: String) : Exception(message)  // blank input / nothing resolved

class KokoroLexicon(val lower: Map<String, String>, val caseSensitive: Map<String, String>) {
    fun filteredTo(allowed: Set<String>): KokoroLexicon
    companion object {
        fun fromMisaki(gold: InputStream, silver: InputStream? = null): KokoroLexicon
        fun fromMisaki(gold: File, silver: File? = null): KokoroLexicon
        val EMPTY: KokoroLexicon
    }
}

object ArpabetToMisaki { fun convert(arpabet: String): String? }   // "HH AH0 L OW1" -> "həlˈO"

object KokoroCustomLexicon {
    class Resolved(val lexicon: Map<String, String>, val revision: String)
    fun resolve(store: KokoroPronunciationStore, fandom: String? = null, workID: String? = null): Resolved
    fun resolve(corrections: PronunciationCorrections, fandom: String? = null, workID: String? = null): Resolved
}
```

How the adapter is expected to use it (this is iOS's flow):

1. Once per pack: `KokoroLexicon.fromMisaki(us_gold.json, us_silver.json).filteredTo(vocabChars)`
   (about 0.5 s and ~180k entries per map on a desktop JVM; measure on a phone), and
   `punctuationFromVocab(vocab keys)`.
2. Fallback: `KokoroG2PFallback { word -> ArpabetToMisaki.convert(miniBart(word)) }`. `word` is
   already lower-cased and stripped to letters, digits and `'`. Return `null` to skip the word.
   Exceptions propagate out of `phonemize` (iOS aborts the utterance the same way).
3. At each playback start: `KokoroCustomLexicon.resolve(store)` then
   `phonemizer.withCustomLexicon(resolved.lexicon)`; key any phoneme cache on `resolved.revision`
   (iOS `KokoroSpeechSessionCache` does this).
4. Per utterance: `phonemize(text)`, catching `KokoroG2PException` for blank or unpronounceable text.
   The phonemizer is immutable and thread-safe if the fallback is.

This package created no `KokoroPhonemizer.kt`: that name belongs to the engine's interface, and
the adapter implements it over `KokoroEnglishPhonemizer`.

## Tests

Plain JUnit 4 in `android/app/src/test/java/io/github/cidy02/kudos/reader/speech/kokoro/`. Each
test names its Swift original in a comment. 163 tests; all pass on a desktop JVM (see CI below).

| Android test | Mirrors |
|---|---|
| `KokoroEnglishPhonemizerTest` | FluidAudio `KokoroAneEnglishPhonemizerTests.swift` (all 30 cases), plus Android-only cases (no fallback, observer, combining marks, `withCustomLexicon`, vocab punctuation) |
| `KokoroEnglishRecoveryTest` | `KudosTests/KokoroAneEnglishPhonemizerTests.swift` (all 14) |
| `KokoroEnglishWeakFormTest` | `KudosTests/KokoroAneEnglishWeakFormTests.swift` (all 19) |
| `KokoroEnglishPossessiveTest` | `KudosTests/KokoroAneEnglishPossessiveTests.swift` (all 9) |
| `KokoroEnglishStemmerTest` | `KudosTests/KokoroAneEnglishStemmerTests.swift` (all 19) |
| `KokoroEnglishTextNormalizerTest` | FluidAudio `EnglishTextNormalizerTests.swift` (all 23) and `EnglishInitialismsTests.swift` (all 6), plus number-word cases |
| `KokoroRespellingTest` | `KudosTests/KokoroRespellingTests.swift` (all 9) |
| `KokoroInlinePronunciationParityTest` | `KudosTests/KokoroInlinePronunciationTests.swift` (all 9), against the existing Android parser |
| `KokoroLexiconTest` | Android only: Misaki loading (gold over silver, POS `DEFAULT`, `grow_dictionary`), vocab filter, ARPABET map, corrections merge and revision |

Two FluidAudio upstream cases are asserted with the **patched** result: `I want to go` and the
empty-lexicon case. Upstream expects `tu`/`tˈO`; Kudos patch 6 (the `the`/`to` sandhi) rewrites
`to` before a consonant to `tə`, and that is what iOS speaks. Kudos deletes the upstream `Tests`
folder (`Scripts/fetch-fluidaudio.sh`), so iOS never runs those two as written.

No fixture holds Misaki data: every lexicon in the tests is invented words or the iOS suites' own
stand-ins.

## What matches iOS

- Lookup order and every recovery rule, including the guards (letter plurals `PS`/`BS`, Roman
  numerals, trailing-run-only de-elongation, the 48-character cap, `P-S`, `XXX-II`).
- Stemmers and allomorphs exactly as patched (`ptkfθ`, `ᵻ`, `ʧ`/`ʤ`, `US_TAUS` tapping, the `ing`
  doubling class).
- `the`/`to` sandhi, tri-state `future_vowel`, quotes transparent, all-caps untouched, a
  correction outranks the pass.
- Word splitter: internal `'` and `-`, the six leading-apostrophe words, smart apostrophes folded,
  punctuation glued to the previous word, unsupported punctuation dropped.
- Character handling follows Swift `Character` (a letter plus combining accent is one character
  and stays in its word), `lowercased()`, and Foundation's whitespace and `normalizeKey` sets.
- Corrections: exact spelling first, values verbatim, work over fandom over global, iOS's SHA-256
  revision token (same separators; keys sorted by code point).

## Deliberate differences (and how to reverse each)

1. **No NeMo pass.** iOS runs `EnglishTextNormalizer.normalizeForFrontend`: FluidAudio's NeMo FST
   normaliser (text-processing-rs v0.3.0, Apache-2.0) first, and the
   conservative pass ported here only when NeMo changes nothing. So iOS also reads `$5`, `1,234`,
   `50%`, dates, measures, `Dr.`/`Mrs.` and similar; Android reads only the forms listed in
   `KokoroEnglishTextNormalizer`. Where both read a number they can differ: NeMo's own fixtures say
   `123` is "one hundred and twenty three" and a bare `13000` is read digit by digit, while the
   pass here says "one hundred twenty three" and "thirteen thousand". Porting NeMo means shipping
   its grammars and an FST runtime, which is a package of its own. Reverse: pass another
   `textNormalizer` to the constructor; the text-processing-rs `tests/fixtures/en/*.txt` files are
   a ready test oracle.
2. **`twelfth`.** iOS's fallback interpreter says "one hundred twelveth" for `112th`. That branch
   only runs on iOS when NeMo has declined the text, and NeMo says "twelfth", so Android says
   "twelfth". Reverse: drop the `twelve` line in `KokoroNumberReader.addOrdinalSuffix`.
3. **Lexicon source.** iOS reads FluidAudio's `us_lexicon_cache.json` (Hugging Face; its licence
   and provenance are not established, READ-15). Android builds the same two maps from Misaki's own
   `us_gold`/`us_silver`: gold over silver, `grow_dictionary` applied as Misaki applies it, POS
   entries take `DEFAULT`, all-lower-case keys in `lower` and the rest in `caseSensitive`. If the
   cache differs from Misaki (extra entries, other POS choices), Android differs word by word. The
   cache could not be downloaded here to compare. Reverse: a loader for the cache's
   `{lower, caseSensitive}` token-list format is a few lines, if its licence is ever cleared.
4. **OOV fallback model.** iOS's BART G2P emits Misaki phonemes. Android's mini-bart-g2p emits
   ARPABET, mapped by `ArpabetToMisaki`. Stress goes before the vowel as Misaki writes it; `AH` and
   `ER` split on stress. Not modelled: American flapping (`butter` comes out `bˈʌtəɹ`, Misaki's
   lexicon has `bˈʌɾəɹ`) and reduced `ᵻ`. Only out-of-vocabulary words (mostly names) are affected;
   whether it is audible is a listening question.
5. **Correction scope.** iOS playback calls `resolved()` with no fandom or work, so only global
   corrections are spoken (fandom and work layers exist, sync and back up, but are never read
   aloud). Android's sherpa path today passes the reader's fandom and work. `resolve` takes both as
   optional; for iOS parity the adapter passes `null`s. Owner call; either choice is one argument.
6. **Mutability.** iOS sets the corrections on the manager actor (`setEnglishCustomLexicon`);
   Android returns a new immutable phonemizer (`withCustomLexicon`). Same effect, no locking.
7. **Errors.** iOS throws `KokoroAneError.inputProcessingFailed`; Android throws
   `KokoroG2PException` for the same two cases.
8. **No logging.** iOS logs a missing letter for `AI`/`US` and each nil G2P word. The Android
   classes are pure Kotlin (testable without Robolectric); `fallbackObserver` is the hook for
   anything the adapter wants to record (it is also iOS's guessed-words feed).
9. **Grapheme clusters** are approximated (base + combining marks, variation selectors, emoji
   modifiers, ZWJ continuations, CR LF), not full UAX #29. Only exotic emoji sequences can split
   differently, and those are punctuation tokens that are dropped either way. Greek final sigma
   lower-cases with context on the JVM and without it in Swift; irrelevant to English.

Not ported, because they are not English G2P: Mandarin/Japanese frontends; iOS's speech text
pipeline (`KokoroSpeechNormalizer`, `KokoroUtterancePacker`, `KokoroPhonemeBudget` splitting,
pauses) — those belong with the engine/packer work. iOS uses this same US frontend for the British
voices (`bf_*`, `bm_*`); so does Android.

## Licences

- Misaki (hexgrad/misaki): Apache-2.0. Its lexicon data is **not** committed; it ships in the
  voice pack. Its rules (stemmers, sandhi sets) are ported via FluidAudio, whose comments call
  `misaki/en.py` MIT; the repository's `LICENSE` is Apache-2.0 (checked at `fba1236`). Both are
  permissive.
- FluidAudio (FluidInference/FluidAudio): Apache-2.0. The phonemizer is a port of its code plus
  Kudos's own patches. When the engine ships, Android's About/notices should credit FluidAudio
  (iOS already does) and Misaki. Not done here: notices are another package.
- text-processing-rs (NeMo port): Apache-2.0; read for comparison only, nothing ported.
- No number library (no `num2words`), no eSpeak, no new Gradle dependency.

## What could not be checked

- Byte-for-byte output against iOS on real prose: needs the iOS cache and a device (or a Mac
  running FluidAudio) on the same text. The suites above pin every rule iOS tests.
- The content of `us_lexicon_cache.json` versus Misaki's JSON (Hugging Face not reachable here).
- NeMo's English output for the forms the conservative pass also handles (only its fixtures were
  read).
- Load time and memory of the full lexicon on a phone (JVM: about 0.5 s, about 180k entries per
  map; run once per pack load, off the main thread).
- How mini-bart's mapped output sounds against iOS's BART for real fanfic names (listening).

## CI

Android workflow run 49442113215 on `13f78967` (two attempts). Both attempts: 4,337 tests
(the base's 4,174 plus this package's 163), none of this package's tests failed, and no compiler
warning in the new files. The job still ends red for reasons that are not this package's:

- `lintDebug`: the same 19 errors as the base (first in `support/ShakeDetector.kt`).
- Robolectric/Compose timeouts that change from attempt to attempt: attempt 1
  `OwnWorksScreenTest` and `ReadingLogServiceTest`; attempt 2 `CoverArtBackupTest`,
  `ActionParityFormsTest` and `LibraryHistoryScreenTest` (each passed in the other attempt). The
  base's last Android run failed the same way (`SettingsA66ParityTest`).
