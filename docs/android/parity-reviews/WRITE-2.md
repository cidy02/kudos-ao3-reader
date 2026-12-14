# WRITE-2 — AO3 word counter parity and shared goldens

## What changed and why

Android's `AO3WordCounter` now counts exactly as iOS's does.

- **Join_Control.** ZWNJ (U+200C) and ZWJ (U+200D) are word characters, as in Ruby's Unicode `[[:word:]]`, which
  otwarchive's `WordCounter` uses. "a‌b" (with a ZWNJ) is now 1 word, not 2. "日‌本" is 3: two Han characters plus the
  joiner as a word of its own. Persian words written with a ZWNJ are one word. In an emoji sequence each lone ZWJ is a word,
  as AO3 counts it: the golden `w-emoji` ("I 💖 you" plus a three-person family emoji) is 4.
- **`measure()`.** A new `AO3WordCounter.Breakdown(total, scriptCharacters)`, with `measure(html)` and
  `measureText(text)`. `count`/`countText` now call these, as on iOS. `scriptCharacters` counts the tokens from
  Han, Hiragana, Katakana or Thai (`CHARACTER_COUNT_SCRIPTS`). Nothing on Android calls it yet. It is there for the
  per-chapter word/character unit detection that iOS's `AO3EPUBChapterWordCounter` does.
- **Shared goldens run on Android.** The unit tests read `editor-core/test/golden/words.golden.json`,
  `words-cases.json` and `sanitize.golden.json`. These are the same files iOS (`AO3WordCounterGoldenTests.swift`) and
  editor-core's JS counter use. The test reads them from where they live in the repo, by walking up from the Gradle
  module's working directory, as `CrossPlatformRestoreTest` does for `KudosTests/Fixtures`. Nothing is copied, so
  there are no copies to keep in step. If the files can't be found, the test fails; it is never skipped.

iOS files followed: `kudos-ao3-reader/Models/AO3WordCounter.swift`, `KudosTests/AO3WordCounterTests.swift`,
`KudosTests/AO3WordCounterGoldenTests.swift`, `editor-core/src/words/index.ts`.

## Tests

- `AO3WordCounterTests.kt`, three assertions fixed to iOS's values: `a‌b` = 1 and `日‌本` = 3
  (`wordCharactersAreRubysWordClass`), and `a‍b` = 1 (`supplementaryScriptsAndInheritedMarksUseCodePoints`,
  an Android-only test that held the same old behaviour).
- New: `persianZeroWidthNonJoinerStaysInsideTheWord`, from the Persian example in the iOS counter's doc comment.
- New: `measureCountsScriptCharactersAlongsideTheTotal`, which checks `measure()`. iOS has no direct test of
  `measure`; the values were worked out by hand from the algorithm.
- New: `AO3WordCounterGoldenTests.kt`, which mirrors iOS `storedContentCountsAsAO3ShowsIt` (more than 1,900 cleaned
  corpus cases, all must match) and `handWrittenCasesCountAsAO3CountsThem` (more than 90 cases, all must match except
  the same eight raw-only differences iOS skips). It also has `theGoldensCoverTheJoiners`, which pins the four joiner
  cases.
- Before pushing, I ran a local JVM prototype of the same algorithm with jsoup 1.15.3 against the goldens. All 1,969
  stored cases matched, and the hand-written mismatches were exactly in iOS's raw-only set. Without Join_Control, four
  hand-written cases fail (`w-swift-zwnj`, `w-swift-zwnj-han`, `w-zwj`, `w-emoji`).

## Decisions

- **Join_Control as two code points.** I test for U+200C and U+200D directly instead of using a regex property.
  Unicode's Join_Control property is exactly these two characters and is stable. To undo this, drop
  `point == ZWNJ || point == ZWJ` in `isWordCharacter`.
- **Goldens read in place, not copied.** The package said to copy them into test resources only if the shared files
  can't be read. They can, so there is one source of truth. If WRITE-3 later adds a test-resources copy, it should read
  them the same way, or add a check that the copy matches byte for byte.
- **No change to `.github/workflows/android.yml`.** It is outside `android/`. The Android workflow only runs when
  `android/**` changes, so a change to `editor-core/test/golden/**` alone won't re-run these tests until the next
  Android push. Suggested follow-up: add `editor-core/test/golden/**` to that workflow's `paths`.

## What could not be checked

- Nothing was built or run locally with Gradle, because there is no Android SDK here. CI is the check.
- Unit tests run on the host JDK 21, which uses its own Unicode tables. On a phone, `Character.UnicodeScript` and
  `isAlphabetic` come from the device's ART/ICU, which may use a different Unicode version. Characters added in newer
  Unicode versions could be counted differently on older Android releases. Only a person on a real phone can check
  this, and only for characters newer than the device's Unicode data. Everyday text is not affected.

## CI

Android workflow run 49202339778 on e20864cc ended in **failure**, but none of the failures come from this
package. Both match the base run on `claude/android-parity-merge` (49199914550 on 9771d622):

- `:app:compileDebugUnitTestKotlin` fails in `backup/streaming/ManifestStagingTest.kt:66–67` (nullable
  `readingSessions`/`annotations`). The base fails the same way. So CI ran **no** unit tests, these included.
  The compiler reported no errors in this package's files.
- `:app:lintDebug` fails on `support/ShakeDetector.kt:271` (MissingPermission). This is the known base failure.

Because CI could not run the tests, I compiled and ran them locally on JDK 21 with the Kotlin 2.0.21 compiler,
jsoup 1.15.3, kotlinx-serialization-json 1.6.2 and JUnit 4.13.2, with `android/app` as the working directory, as
Gradle uses. These are older library versions than the app's (jsoup 1.22.2, serialization 1.11.0). All 17 tests in
`AO3WordCounterTests`, `AO3WordCounterGoldenTests` and `WritingWordCountTests` passed. When the base unit-test compile
is fixed, CI should run them for real.
