# WAVE0: every wave 0 package on one branch

Branch `claude/android-parity-wave0`, cut from `claude/android-parity-merge` at 72a8c0e0. It
combines every wave 0 package so reviewers can see they work together, and so wave 1 has one
base to build on. Each package was merged with a plain `git merge --no-ff` commit (no rebase, no
squash), in this order:

| # | Package | Branch head merged | Merge commit |
|---|---|---|---|
| 1 | HAPTICS (lint fixes first, so the base lint is clean) | 87b8299e | 34d714fc |
| 2 | DATA-1 | 0cefbda8 | 7bb29008 |
| 3 | NET | 2e6934c0 | e2db3828 |
| 4 | WORK-1 | 5f00264b | 63d0988f |
| 5 | WRITE-2 | cfcb049f | f60df75b |
| 6 | SHELL-1 | cbab840f | 550612c2 |
| 7 | SHELL-5 | 33bd9777 | b5fb33a9 |
| 8 | SHELL-6 | 2ada31a8 | 4bf8126f |
| 9 | READ-1 | c7d4b597 | dbc98583 |
| 10 | NOTICES | 6971147e | d44feea3 |
| 11 | WRITE-3 (stacked on NOTICES) | 8477bed0 | 60417354 |
| 12 | DATA-9 | b1080065 | 2c26b05e |
| 13 | READ-15 | 25717cd8 | 9414ed1e |
| 14 | KOKORO (already contains KOKORO-ENGINE and KOKORO-G2P) | 875b67f9 | 311c8adb |

Each package's own review note (`docs/android/parity-reviews/<ID>.md`) still describes its
changes, decisions and how to reverse them. This note covers only what combining them needed.

## Conflicts and how each was resolved

Every merge commit message repeats its own entries.

### Textual conflicts

- **ManifestStagingTest.kt (WORK-1).** HAPTICS, DATA-1, NET and WORK-1 each carry the base's
  two-line `.orEmpty()` fix (5382dde4). The first three are byte-identical to the base and merged
  away. WORK-1 wrote it as `(x?.size ?: 0)`. That is the same value, so the base lines were kept.
- **WorkDetailScreen.kt bookmark save (WORK-1 × HAPTICS).**
  - HAPTICS added `haptics.error()` to the old `createBookmark` failure branch.
  - WORK-1 replaced that call with `saveBookmark` and its `Failed` / `Changed` / `Saved` result.
  - Resolution: WORK-1's code, with the error haptic on `Failed` only. iOS
    `AO3WorkActionsModel.submitBookmark` bumps `writeFailures` on an error and on
    `authenticationRequired`, but not on `AO3BookmarkChanged`.
- **app/build.gradle.kts (READ-1 × HAPTICS).** HAPTICS' `lint { textReport }` block and READ-1's
  `packaging { jniLibs.excludes += "**/libkudosmupdf.so" }` block met at the same spot. Both
  were kept.
- **account/AboutScreen.kt (NOTICES × SHELL-5).**
  - NOTICES rebuilt About: What's New, link rows, the Licence, Components, Legal Notices and
    Third-Party Notices pages, and credits in `AboutCredits.kt`.
  - SHELL-5 sent the old screen's links through the app's link router (`LocalAO3LinkOpener`,
    iOS `router.open`).
  - Resolution: NOTICES' screen, with SHELL-5's change applied to it. Each
    `openUrl(context, url)` call is now `linkOpener.open(url)`, and NOTICES' private `openUrl`
    helper is gone.
- **account/AboutScreen.kt `AboutLegalNoticesPage` (WRITE-3).** WRITE-3 added the
  `onOpenEditorNotices` parameter, and the combined side used the link opener. Both were kept.
- **android/.gitignore (KOKORO × READ-1).** KOKORO added `app/libs/*-classes.jar` just above
  the MuPDF block, which READ-1 deleted. The new line was kept and the MuPDF block left out.
- **gradle/libs.versions.toml (KOKORO × READ-1).** READ-1's `pdfboxAndroid` and KOKORO's
  `onnxruntime` version lines met at the same spot. Both were kept, in alphabetical order.

### Auto-merged files worth a look

Git merged these without a conflict. Each was checked by reading it and by the CI build.

- `HomeScreen.kt` (HAPTICS and NET): separate hunks.
- `AppNavHost.kt` (SHELL-5 and NOTICES): NOTICES' `onMarkChangelogSeen` sits beside SHELL-5's
  router.
- `AuthorProfileScreen.kt` (HAPTICS and SHELL-5).
- `WorkDetailScreen.kt`, apart from the hunk above (HAPTICS, WORK-1 and SHELL-5).
- `KudosApplication.kt` (SHELL-6 and KOKORO).
- `third_party_notices.txt` and `AboutCredits.kt` (NOTICES and WRITE-3).

### Cross-package fixes made in the merge commits

- **READ-1 × NOTICES (in d44feea3), as READ-1's review note and `docs/android-port/DECISIONS.md` ask.**
  - `third_party_notices.txt`: entry 24, MuPDF (AGPL-3.0, with its
    `Vendored: android/Scripts/build-mupdf.sh` line), is replaced by a PdfBox-Android entry:
    - `Maven: com.tom-roush:pdfbox-android:2.0.27.0`, Apache-2.0.
    - Notices for the resources its AAR carries. Each was checked against the files in the
      AAR that READ-1 had already downloaded and verified:
      - Adobe CMaps and glyph lists: BSD-3-Clause, text as in the files.
      - The core-14 AFM metrics: Adobe's AFM notice.
      - `Scripts.txt` and `BidiMirroring.txt`: the Unicode data-files licence.
      - Liberation Sans 2.1.5: OFL-1.1, Appendix D. The copyright lines come from the font's
        name table.
  - `AboutCredits.kt`: the MuPDF component row and its Legal Notices part become
    PdfBox-Android, Apache-2.0.
  - `ThirdPartyNoticesTest`: the MuPDF clause only ran while `build-mupdf.sh` existed, and
    READ-1 deleted that file. The clause now asserts that no `build-mupdf.sh` Vendored line
    comes back.
- **KOKORO × NOTICES (in 311c8adb), as KOKORO-JOIN's review note lists.**
  `ThirdPartyNoticesTest` and check-invariants rule 6 read `app/build.gradle.kts` as text. So
  they see the v1 lines in both the default build and the `-Pkudos.kokoroV1=true` build.
  - Entry 20, sherpa-onnx, gains
    `Vendored: android/app/libs/sherpa-onnx-1.13.6-classes.jar`, compile-only in the v1 build.
  - Entry 21, ONNX Runtime, gains
    `Maven: com.microsoft.onnxruntime:onnxruntime-android:1.32.0` and says which build carries
    which copy.
  - Entry 23, Kokoro TTS voices, names the v1.0 weights pack.
  - New entries, placed beside the other voice parts:
    - 24 kokoro-onnx: MIT, full text.
    - 25 Misaki: Apache-2.0.
    - 26 FluidAudio: Apache-2.0.
  - PdfBox-Android, the desugared library and the Rich Text editor move to 27–29.
  - `AboutCredits.kt` gains the three matching Open-Source Components rows, in the same order.
    The ONNX Runtime row now says it also runs on its own in the v1 build.
  - mini-bart-g2p gets no entry. KOKORO-JOIN says to add one only once a person has checked
    its licence.
  - The eSpeak NG entry stays, because the default build still ships it.

## Fixes after merging

Each is its own commit.

- **9fdd988b `KudosApp.kt:206` passes `settings.app.chosenAccentColorHex` to `KudosTheme`**
  (SHELL-1 decision 1). Before this, the call passed the resolved accent, so a user who never
  chose one saw AO3 Red #821019 on Sepia instead of iOS's #990000.
- **db643472 `web/BrowserThemeStyle.kt:182`: the Dark web view background is #16161B.** iOS
  `WebBrowser` uses `theme.backgroundHex`, and Android had #16161A. This is a SHELL-1 follow-up.
  `BrowserThemeStyleTest` now asserts the iOS value.
- **f8e2fe07 `settings/SettingsPages.kt:259`: the Appearance theme tiles use iOS's colours.** iOS
  `ReaderThemeTile` draws each tile in `ReaderTheme.backgroundColor` and `textColor`:
  - Sepia #FBF0D9 / #5B4636 (Android had #F4E8D7 / #574434).
  - Dark #16161B / #CFCFD4 (Android had #16161A / white).
  - OLED black / #CFCFD4.
  - Light white / #1E1E1E.

  The tile's glyph is not changed: iOS draws a serif "Aa", Android draws text lines.

Combining the branches needed no compile or test fix. The first combined run (below) built both
variants, and lint passed.

## Self-review findings

Each package's diff was skimmed again on the combined branch, against the iOS code where a value
was in doubt. The three clear, small bugs found are fixed above. The rest are listed here, and
none is fixed here.

- **WRITE-2, `network/ao3/writing/AO3WordCounter.kt:33`.** `measure()` and `Breakdown` have no
  caller outside tests. They are groundwork for iOS's per-chapter word/character unit detection
  (`AO3EPUBChapterWordCounter`), which Android does not have yet. Until that lands they are dead
  code.
- **NET, `network/ao3/AO3UserAgent.kt:49`.** `AO3AutomatedFeature` declares eight features, and
  Android sends only `update-checks` and `update-search`. The other six exist so later ports use
  iOS's names, as the KDoc says. This is not a bug.
- **NET, `network/ao3/AO3RequestCoordinator.kt:134`.** `budgetedStart` returns the list of
  starts to keep, but the coordinator uses only `.first` and trims `recentStarts` itself. That
  is harmless, but the second half of the pair is unused in production.
- **SHELL-1, `settings/SettingsChrome.kt:102`.** `SettingsPage` still special-cases
  Dark to `SurfaceDark`. Since SHELL-1, `tokens.background` is already `SurfaceDark` on Dark, so
  the branch is now redundant. It is not wrong.
- **SHELL-1 follow-ups still open.** All of these are in SHELL-1's own note.
  - `reader/ReaderScreen.kt:1327` and `reader/CustomizeThemeSheet.kt:328` parse the stored hex
    directly rather than `accentColorFor(stored, theme)`, so a stored legacy #990000 reads as
    AO3 Red there.
  - The Settings accent picker has no Sepia "Default accent colour" swatch.
  - `ui/subject/SubjectComponents.kt` draws the wash over `cardBackdrop`, where iOS uses
    `contentBackdrop`.
  - Call sites still use `favoriteGold` or raw red/green instead of `KudosTokens.semantic`.
- **SHELL-1, `settings/SettingsPages.kt:277`.** The theme tile draws text lines, where iOS draws
  a serif "Aa" in the theme's ink. This is a design difference for a screen package.
- **SHELL-5, `app/AO3LinkRouter.kt:15`.** `OpenWork.chapterId` is parsed but Work Detail does not
  open at that chapter yet. SHELL-5's note says so.
- **SHELL-6, `app/PrivacyGate.kt:123`.** `handleScenePhase(Background)` clears the reveals but
  does not bump `revealGeneration`. As a result, a biometric prompt still showing when Kudos was
  backgrounded can reveal after the person returns. This is deliberate and documented in the
  KDoc: on older Android the PIN fallback is a separate screen that reads as a background.
- **KOKORO.** `KokoroEngineSwitch` is a build-time switch, so the Listening copy and the voice
  migration only run in `-Pkudos.kokoroV1=true` builds. The default APK still ships sherpa-onnx
  and eSpeak NG (see `docs/android-port/DECISIONS.md`). mini-bart-g2p is not wired in (KOKORO-JOIN
  "What a person must still do").
- **READ-15** changes only its review note. **DATA-9** adds tests and fixtures only. Nothing to
  report for either.
- **DATA-1, HAPTICS, READ-1, WRITE-3.** Nothing beyond what their own review notes record.

## CI

Workflow "Android": the default job (`./gradlew build`: compile, unit tests, lint, release
package) and the `kokoro-v1` job (`assembleDebug testDebugUnitTest -Pkudos.kokoroV1=true`).

- **Run 49620709970 / 49620710056, attempt 1, on 9fdd988b.**
  - Kokoro v1.0 job: 4,596 tests, 1 failed. The failure is the known flake
    `CoverArtBackupTest`, a coroutine timeout.
  - Default job: 4,596 tests, 3 failed. Lint passed with 0 errors (125 warnings).
  - Two of the three failures are known flakes: `Brief3caScreenTest`, a Compose timeout, and
    `ReadingLogServiceTest`.
  - The third is `WritingChapterFormScreenTest.totalFailureOffersOnlyRetryAndDoesNotRepeatTheChapter`,
    a `RuntimeException` from a Robolectric `Handler`. No wave 0 package touches the chapter form
    or its test, so it was rerun.

- **Run 49620710056, attempt 2.** The default job stopped while resolving a Gradle plugin,
  before any build or test ran. The pushes below cancelled the Kokoro job.
- **Run 49626066099 on 168bc349: the fixes above plus this note.** Every job compiled.
  - Attempt 1:
    - Default job: 4,596 tests, 2 failed. Both are known flakes: `ReadingLogServiceTest` and
      `SettingsSet1ParityTest`, a Compose timeout.
    - Kokoro v1.0 job: 4,596 tests, 4 failed: `ReadingLogServiceTest`,
      `CommentsViewModelDraftTest`, `OwnWorksScreenTest`, and
      `Parity3hgControlsTest.compactQueueCardsShare…`. That last one is a Compose `waitUntil`
      that passed in every other job.
  - Attempt 2:
    - Default job: Robolectric could not fetch its `android-all` jar from Maven, so the screen
      tests failed in class setup.
    - Kokoro v1.0 job: 4,596 tests, 1 failed (`ReadingLogServiceTest`).
  - Attempt 3:
    - Default job: 4,596 tests, 1 failed (`ReadingLogServiceTest`). Lint passed with 0 errors
      (125 warnings, 16 hints).
    - Kokoro v1.0 job: Maven Central answered 429 for a Robolectric jar before any test ran.

Across these runs every test except one has passed in both variants. The exception is
`ReadingLogServiceTest.readerViewModelRecordsLocatorActivityAndClampedListeningMode`. It is on
the known-flaky list, but on this branch it failed in 5 of the 6 jobs that ran tests. It fails
sometimes on an assertion and sometimes on its 5-second `withTimeout`. On the base branch and on
the KOKORO, WORK-1 and HAPTICS branch runs it passed.

No wave 0 package changes the code it drives:
- `ReadingLogService`, `ReaderRepository`, `WorkRepository`, `AnnotationRepository` and the
  database are unchanged since the base.
- `ReaderViewModel` changes only in WORK-1's kudos session check, which the test does not call.
- `SettingsRepository` changes only in KOKORO's voice migration, which the test does not call.
- No new test leaves `Dispatchers.Main` set.

The likeliest cause is timing. The test moves its clock while `ReaderViewModel`'s
session-lifecycle queue may still be running, and the combined suite has 200 more tests in one
JVM. It needs a device-free look by a person. One way to make it deterministic is to wait for
the queue before each `advance`. It is not fixed here, because the cause could not be confirmed
without running the suite.
