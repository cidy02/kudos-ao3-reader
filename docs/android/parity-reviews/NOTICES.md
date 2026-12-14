# NOTICES: About › Licence, Components, Legal Notices and bundled third-party notices

Package: NOTICES, which merges SHELL-8, FIND-23 and the notices part of READ-15.
Branch: `claude/android-parity-notices`, based on `claude/android-parity-merge` (81812d76).

## What changed and why

Android's About credited only Jsoup, Readium and ao3_api, and the app shipped no third-party
notices. iOS has About plus Legal Notices plus a bundled notices file. Android now follows
the same layout.

iOS files followed:

- `kudos-ao3-reader/Settings/AboutView.swift`: `AboutBoardCopy`, the What's New card,
  `aboutLinks`, `components`, the footnote disclaimer and `SystemLegalNoticesOverview`.
- `kudos-ao3-reader/Settings/LegalNoticesView.swift`: the document titles, the monospaced
  text and the missing-file message.
- `kudos-ao3-reader/Legal/ThirdPartyNotices.txt`, the source of the Apache-2.0, MIT and BSD
  texts.
- `KudosTests/SystemBoardCopyTests.swift` and `Scripts/check-invariants.sh` rule 9.

Android changes:

- `account/AboutScreen.kt` is rewritten as a nested NavHost with five pages:
  - **About** keeps the existing identity panel. Below it are a What's New card, whose
    heading opens the changelog sheet (Done marks the changelog seen, as on Home), and the
    iOS link rows in iOS order: Help & Feedback, Report a Bug, Source on GitHub,
    Licence (AGPL-3.0), Open-Source Components, Legal Notices. Then the iOS disclaimer.
  - **Licence** shows the bundled AGPL text.
  - **Open-Source Components** lists every shipped or downloaded part with its licence,
    what it does and a link.
  - **Legal Notices** has the same three sections as iOS: Kudos, Open-source parts (with a
    Third-Party Notices row) and AO3.
  - **Third-Party Notices** shows the bundled notices file in small monospaced, selectable
    text. A missing file shows iOS's "This notice file is missing from the app bundle.
    Please report this as a bug."
- `account/AboutCredits.kt` (new) holds the copy and credits as plain Kotlin, so tests can
  check them.
- `res/raw/license.txt` is a byte copy of the repository `LICENSE`.
- `res/raw/third_party_notices.txt` has 25 entries, then four appendices:
  - A: Apache-2.0
  - B: GPL-3.0
  - C: GPL-2.0 with the Classpath exception
  - D: OFL-1.1

  Each entry gives:
  - a Maven line with the pinned version, or a `Vendored:` line for the AAR or the MuPDF
    build script
  - the licence
  - the copyright
  - the licence text, or a pointer to the appendix that holds it
- `settings/SettingsChrome.kt`: `SettingsPage` takes an optional `onBack`, passed to
  `ProvidePushedShellChrome`. Without it, the toolbar Back on an About subpage would close
  the whole About route instead of going back one page.
- `app/AppNavHost.kt` passes `markChangelogSeen` to About.
- `app/build.gradle.kts` gains an opt-in `thirdPartyLicenceReport` task. It prints:
  - each release runtime module with the licence its POM declares, following parent POMs
  - NOTICE and non-Apache LICENSE files
  - bundled fonts
  - the native libraries and phonemizer markers inside the sherpa-onnx AAR

  It does not run as part of `build`. This is how the licences below were checked, since
  this machine has no Gradle cache.
- `Scripts/check-invariants.sh` gains rule 6, the Android form of iOS rule 9:
  - `license.txt` must equal `LICENSE`
  - the notices file must exist
  - every `files("libs/…")` AAR must have a `Vendored:` line in it

## Tests

`account/ThirdPartyNoticesTest.kt` has 10 JVM tests:

- Every dependency the app ships from `libs.versions.toml` has a notices entry at its pinned
  version. Mirrors iOS `check-invariants.sh` rule 9.
- Every vendored library has an entry.
- The notices name no module the build doesn't declare.
- About's component rows match the notice headings, in order.
- Component and Legal Notices licences match the notices' `License:` lines.
- The bundled licence equals the root `LICENSE`.
- The notices call Kudos AGPL, not GPL.
- `aboutWhatsNewBulletsMatchLiveBoard`. Mirrors iOS
  `SystemBoardCopyTests.aboutWhatsNewBulletsMatchLiveBoard`.
- Document paragraph splitting.

The unit tests can't run in CI. The base branch's `compileDebugUnitTestKotlin` fails in
`backup/streaming/ManifestStagingTest.kt:66–67`, so no Android unit test runs there. I ran
this test class locally with Kotlin 2.0.21 and JUnit 4.13.2: **10 of 10 pass**. With a wrong
pinned version and a renamed entry, the expected two tests fail.

`check-invariants.sh` passes. Removing a `Vendored:` line makes rule 6 fail as intended.

## Licences: how each was checked

CI ran the report task on the real `releaseRuntimeClasspath`, which has 243 modules.

- **POM licences.** Every module is Apache-2.0 except:
  - jsoup: MIT, "Copyright (c) 2009-2026 Jonathan Hedley"
  - Readium: BSD-3-Clause
  - `datastore-preferences-external-protobuf`: BSD-3-Clause. Its LICENSE file has no
    copyright line. "Copyright 2008 Google Inc." comes from upstream protobuf.
- **NOTICE files.** The kotlinx.coroutines and Apache Commons (Compress, IO, Codec, Lang)
  NOTICE files were read and copied.
- **Desugaring.** `desugar_jdk_libs` 2.1.5 declares GPL-2.0 with the Classpath Exception
  (OpenJDK code). Its jars also carry R8's BSD-3 licence. Both are credited.
- **Readium's bundled fonts.**
  - AccessibleDfA: OFL 1.1, © Orange 2015.
  - iA Writer Duospace: OFL 1.1. Its licence file is IBM Plex's, © 2017 IBM Corp.
  - OpenDyslexic-Regular.otf v2.001: **not OFL.** Its name table says Bitstream Vera licence
    plus CC BY 3.0 for Abelardo Gonzalez's changes. It has its own entry with the full
    Bitstream Vera text.
- **sherpa-onnx 1.13.6 AAR** (`android/Scripts/fetch-sherpa-onnx.sh`). Contents: native
  libraries for four ABIs (`libsherpa-onnx-jni.so`, `-c-api`, `-cxx-api`,
  `libonnxruntime.so`) and `classes.jar`. There is no LICENSE file inside.
  - sherpa-onnx: Apache-2.0.
  - ONNX Runtime: MIT.
  - The native libraries also contain openfst, kaldifst, kaldi-decoder and
    simple-sentencepiece. All are Apache-2.0 and are listed in the sherpa-onnx entry.
- **Not verified offline.** These copyright holder lines come from upstream knowledge, not
  from shipped files:
  - Readium, Square (OkHttp, Okio), Coil
  - JetBrains (Kotlin, kotlinx.serialization)
  - Tink, ZXing
  - sherpa-onnx, ONNX Runtime
  - eSpeak NG
  - Kokoro (hexgrad)
  - Oracle/OpenJDK
  - protobuf

  The licences themselves are verified, except Kokoro's model licence (Apache-2.0 per its
  model card) and the eSpeak NG licence, which is from upstream.

## espeak-ng finding (READ-15): owner decision needed

- **Linked into the APK.** The eSpeak NG engine is statically linked into
  `libsherpa-onnx-jni.so` and `libsherpa-onnx-c-api.so` in the AAR. The binaries contain
  eSpeak NG's own strings, such as "Wrong version of espeak-ng-data", "Bad rules data in
  '%s_dict'" and "Empty _dict file", and its phondata, phonindex and intonations checks.
  So Android distributes GPL-3.0-or-later object code. eSpeak NG is credited, with the full
  GPL-3 in Appendix B.
- **Downloaded at runtime.** `espeak-ng-data/` is not in the APK. It comes inside the Kokoro
  voice pack that `reader/speech/TTSDownloadWorker.kt` downloads from sherpa-onnx's GitHub
  release. `isModelDownloaded` requires it. The notices say so.
- **Conflict.** GPL-3.0 code linked into an AGPL-3.0 app is legally compatible (AGPL §13).
  But it conflicts with the project's permissive-only dependency rule. The same holds for
  MuPDF, which is AGPL and already slated for removal. Removing eSpeak NG would mean either:
  - a sherpa-onnx build without espeak, with a different phonemizer for Kokoro, or
  - dropping Kokoro.

  That is a product decision outside this package (see also READ-6). iOS's sherpa build
  very likely links eSpeak NG the same way. Its notices should be checked for an eSpeak NG
  credit (an iOS change; not made here).

## Decisions, and how to reverse each

1. **About's pages use a nested NavHost inside the About route** (as Settings does), not
   new account-sheet routes. To reverse, move the four `composable` pages into
   `AppNavHost` routes.
2. **`SettingsPage(onBack = …)`** is a new optional parameter that defaults to the old
   behaviour. To reverse, remove it, and with it the subpages' working toolbar Back.
3. **What's New bullets** follow iOS's rule: platform lines only where they apply. Android
   shows "Read Aloud with natural voices that run on your phone." and the shared Reading
   Queues line, with no Duo line. Change them in `AboutBoardCopy.whatsNewItems`; the test
   pins the iOS-shared line.
4. **Disclaimer.** iOS's one-line disclaimer replaces Android's longer one, and the old
   License section becomes the Licence row (AGPL-3.0). This is iOS's copy, per SHELL-8.
   To reverse, restore the removed section from git history.
5. **The identity panel** (icon, version, tagline) is kept unchanged.
6. **Grouped entries.** Transitive libraries are grouped into "Other AndroidX libraries" and
   "Other supporting libraries" (Guava, Gson, Timber, error-prone annotations and others,
   all Apache-2.0). Each entry still lists every module, so a module can be split into its
   own entry later if needed.
7. **No generator script.** The notices file was generated once from a spec. Only the
   output is committed. Future edits go directly into the text file, and the tests and
   rule 6 catch drift.
8. **Full licence texts** for GPL-3, GPL-2 with the Classpath exception, OFL-1.1 and
   Bitstream Vera are included, because those licences require them.
9. **`thirdPartyLicenceReport`** stays as an opt-in verification task. To reverse, delete
   the task block at the end of `app/build.gradle.kts` and its two imports.

## Left open

- **MuPDF** is credited as AGPL-3.0 while it ships. It was not verified here:
  - CI builds have no MuPDF, because the jniLibs aren't committed.
  - The `thirdparty/` libraries it compiles (FreeType, libjpeg, and others) are
    acknowledged from general knowledge.

  The package that removes MuPDF should remove its entry and its `Vendored:` line.
- **Possible iOS fixes** (not made here, since iOS is out of scope):
  - iOS `ThirdPartyNotices.txt` says Kudos is GPL-3.0; it should say AGPL-3.0.
  - iOS should check its own eSpeak NG credit.
- **Needs a real phone:**
  - About and its subpages on every theme
  - long-document scrolling and text selection in Third-Party Notices (about 98 KB)
  - Back from each subpage, both the toolbar Back and the system Back
  - the What's New sheet from About
  - links opening in the browser

## CI

The last code commit is 364a5dee. Its Android workflow run is **49207790195**, with
result **failure**, but only from the base branch's known failures:

- `compileDebugUnitTestKotlin`: `ManifestStagingTest.kt:66–67`, which is not in this
  package.
- `lintDebug`: 19 errors, 123 warnings and 16 hints. That is the same count as base run
  49199914550 on `claude/android-parity-merge`. The first error is the known
  `support/ShakeDetector.kt:271` MissingPermission.

Everything else passed in the same run:

- `compileDebugKotlin`, `compileReleaseKotlin` and `assemble`
- the Invariants step, including the new rule 6
- the "CI" workflow (run 49207790191)

`packageRelease`, which failed on base and on this branch's earlier runs, did not fail here.
The full lint report artifact couldn't be downloaded from this machine, so "no new lint
errors" rests on the unchanged counts.

The commit that adds this note changes only this file.
