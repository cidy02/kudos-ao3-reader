# READ-1: PDF import on a permissive engine (PdfBox-Android replaces MuPDF)

Branch `claude/android-parity-read-1`, cut from `claude/android-parity-merge` at 5382dde4.

## What changed and why

The Android PDF path ran on MuPDF (AGPL-3.0) through a JNI shim that was built
locally and never committed, so CI-built APKs had no working PDF import, and
shipping one with MuPDF inside would have put the app under the AGPL. READ-1
removes MuPDF and reads PDF text with PdfBox-Android (Apache-2.0), keeping the
shape `PDFWorkConverter.body()` consumes and iOS's cleanup rules.

Removed:

- `android/app/src/main/java/.../works/converters/KudosMuPDF.kt`
- `android/app/src/main/cpp/kudos_mupdf.c`
- `android/Scripts/build-mupdf.sh`
- the MuPDF block of `android/.gitignore` (`build-mupdf/`, `app/src/main/jniLibs/`)
- the MuPDF-only test in `ImportedFileFormatTest`

Added or changed (all under `android/`):

- `PdfTextExtractor.kt` — PdfBox text walk. A `PDFTextStripper` subclass collects
  each page's display lines with their geometry (left, right, baseline, size from
  the text matrix), sorted by position, so runs drawn in any order land on the
  right line. Lines are then grouped into paragraphs by geometry (gap larger than
  the document's typical line spacing, font-size change, left-edge jump, first-line
  indent), joined with `\n` as MuPDF's blocks were. It returns paragraphs per page
  and lines per page (for the calibre label block), or a failure: unreadable or
  password-protected. Empty pages keep their slot, so page counts used by the
  header/footer rule stay true.
- `PDFParagraphRepair.kt` — port of iOS `PDFParagraphRepair.withoutRunningHeadersAndFooters`
  (and its helpers: bare page numbers at page edges, repeated edge lines over a
  page threshold, two passes, separators never removed, first copy of a chapter
  heading kept). Follows `kudos-ao3-reader/Services/PDFParagraphRepair.swift`.
- `ChapterHeadingRules.kt` — port of iOS `PlainTextWorkConverter.isChapterHeading`
  and its prose-subtitle guard, which the header rule needs. READ-3 can reuse it.
- `PDFWorkConverter.kt` — now `convertDocument(title, bytes): Outcome` (Converted
  with EPUB and first-page lines, or Failed with UNREADABLE / PASSWORD_PROTECTED /
  NO_TEXT). `body()` keeps its dehyphenation regex and line reflow, then applies the
  iOS header/footer rule and drops an echoed title, as in
  `kudos-ao3-reader/Services/PDFWorkConverter.swift`.
- `WorkImporter.kt` — one PdfBox read per import gives both the EPUB and the
  calibre lines; failures use iOS's `ImportedDocumentConverter.ConversionError`
  copy for unreadable and password-protected PDFs; the no-text case keeps the
  existing Android message (it mentions scans, as iOS's does).
- `WorkConversionRecord.CURRENT_VERSION` 1 → 2, so `conversionIsStale` offers
  Rebuild for works imported before this.
- `KudosAppContainer.kt` — installs PdfBox's asset loader before the importer is built.
- `app/build.gradle.kts`, `gradle/libs.versions.toml` — `com.tom-roush:pdfbox-android:2.0.27.0`
  with Bouncy Castle excluded; a packaging exclude for `libkudosmupdf.so` so an
  old local checkout that still has the built library can never ship it.

iOS references followed: `Services/PDFWorkConverter.swift`,
`Services/PDFParagraphRepair.swift`, `Services/PlainTextWorkConverter.swift`
(heading rules), `Reading/KudosMuPDF.m` (what the old shim handed over), and
`docs/PDF_ENGINE_MUPDF.md` (defect 5, "prose relocated", is the golden test).

## Licences verified

- `com.tom-roush:pdfbox-android:2.0.27.0`: downloaded the POM, AAR and sources jar
  from Maven Central; the AAR's and sources jar's SHA-1 matched the published
  `.sha1` files. The POM's `<licenses>` block names "The Apache Software License,
  Version 2.0". The jar has no LICENSE file of its own.
- Its POM dependencies are Bouncy Castle (`bcprov`, `bcpkix`, `bcutil`,
  MIT-style). They are excluded anyway (see Decisions).
- Resources inside the AAR (112 asset files), each checked:
  - Adobe CMaps (`fontbox/resources/cmap`) — BSD-3-Clause (Adobe).
  - Adobe Glyph List and ZapfDingbats list — BSD-3-Clause (Adobe).
  - 14 core-font AFM metric files — Adobe's AFM permissive notice.
  - Unicode `Scripts.txt`, `BidiMirroring.txt` — Unicode licence.
  - `additional.txt` — part of PDFBox, Apache-2.0.
  - `ttf/LiberationSans-Regular.ttf` — font name table: version 2.1.5,
    "Licensed under the SIL Open Font License, Version 1.1", copyright Google 2010
    and Red Hat 2012. OFL-1.1 is a permissive font licence; the APK already ships
    OFL-1.1 fonts through Readium navigator 3.3.0 (AccessibleDfA,
    iA Writer Duospace, OpenDyslexic), so this adds no new kind of licence.

**For the NOTICES package (`claude/android-parity-notices`):** when both land, drop
entry 24 (MuPDF) and its `Vendored: android/Scripts/build-mupdf.sh (libkudosmupdf.so)`
line, and add a PdfBox-Android entry (`Maven: com.tom-roush:pdfbox-android:2.0.27.0`,
Apache-2.0) with notices for its bundled resources: Adobe AFM metrics, Adobe Glyph
List and CMaps (BSD-3-Clause), Unicode data files, Liberation Sans (OFL-1.1).

## Tests

New, all with invented text:

- `PDFWorkConverterTest` (Robolectric; PDFs generated in the test with PdfBox) —
  mirrors iOS `PDFWorkConverterTests`: `extractsProseAndRejoinsHardWrappedLines`,
  `dropsRunningHeadersAndPageNumbers`, `dehyphenatesWordsBrokenAcrossLines`,
  `aLineSplitIntoSeveralRunsStaysOneParagraph`, `theTitleIsNotRepeatedAsTheFirstParagraph`,
  `aCalibreMetadataPageFillsInRatingStatusAndFandom` (as line-level reading),
  `anUnopenablePDFFailsWithItsOwnMessage`, `failureMessagesNamePDFAndSayWhatToDo`,
  the no-text-layer case; iOS `PDFConversionQualityTests.threePagePDFDropsRunningHeaderAndPageNumbers`;
  defect 5 of `docs/PDF_ENGINE_MUPDF.md` as a golden (runs drawn out of order, a
  line split into two runs drawn right to left); password vs owner-only
  encryption; curly quotes and accents; empty page keeps its slot. The three
  byte strings the old MuPDF-less refusal test used are kept as unreadable inputs.
- `PDFParagraphRepairTest` (plain JUnit) — ports iOS `PDFParagraphRepairTests`'
  header/footer and chapter-heading cases.
- `PdfTextExtractorParagraphsTest` (plain JUnit) — the paragraph step on invented
  line geometry (blank-line gaps, indents, block quote, centred heading, hyphen).

Kept passing unchanged: `TxtPdfAuthorNoteConversionTest`, `CalibreMetadataTest`.

## Decisions, and how to reverse them

- **Liberation Sans stays in the APK.** PdfBox's font mapper throws if it is
  missing and uses it for any non-embedded font. To drop it: exclude the asset in
  `packaging` and install a custom `FontMapper` with `FontMappers.set()`.
- **Bouncy Castle excluded.** Only certificate-encrypted PDFs need it; those now
  fail as "couldn't be opened". Password-encrypted PDFs work. To support them,
  remove the `exclude(group = "org.bouncycastle")` (adds several MB to the
  unminified APK).
- **Single-column reading order** (`sortByPosition`). Two-column layouts merge
  across columns, as most fic PDFs are single-column. Reverse by turning off
  `sortByPosition` in `PdfTextExtractor.LineCollector` (but defect 5 returns).
- **Paragraph heuristics** are constants in `PdfTextExtractor.startsNewParagraph`
  (gap factor 1.4 × spacing clamped to 1.0–1.6, size change 15%, left jump 25% of
  the measure, indent ≥ max(half the size, 3 pt)). Verse lines still join unless
  indented or short, as before.
- **No 200-character minimum.** iOS falls back to OCR below that; Android has no
  OCR yet (READ-2), so any real text imports and a blank text layer gets the
  existing "scanned PDF" message.
- **Converter version bump is global** (one number, like iOS's `converterVersion`),
  so HTML and TXT imports are also offered Rebuild once. Rebuild is idempotent.
- `PDFParagraphRepair` ports only the header/footer step; iOS's
  `joinBrokenParagraphs` and separator normalisation are left for READ-2.

## Not checked here (device-only)

- The owner's 171-page reference PDF against iOS's paragraphs, and a calibre
  PDF from a real export.
- Import time on a low-end phone (PdfBox is pure Java; a large PDF may take
  seconds — it runs on the IO dispatcher).
- APK size: the run does not report it. Estimate from the artifact: about 1.7 MB
  of classes and 4.6 MB of uncompressed assets, roughly +3 MB compressed. CI APKs
  previously had no MuPDF library at all, so nothing is subtracted.
- Robolectric exercises PdfBox with shadowed `android.graphics`; a device run
  should confirm the same text comes out.
- Docs outside `android/` (`docs/PDF_ENGINE_MUPDF.md` and others) still describe
  MuPDF for iOS and were not edited.

## CI

Android workflow run 49369636320 on 9f43d2c6 (the code commit; this note's commit
touches only `docs/`):

- Attempt 2: 4206 tests, 1 failed, 9 skipped; the failure is the known flaky
  storage test (`SettingsSet1ParityTest.storageLegendUsesTheSameFootprintAndOnlyOpensAvailabilityOnTap`),
  and `lintDebug` reports the base's 19 errors (first in `ShakeDetector.kt`). Both
  are the base run's failures (49217278995), fixed elsewhere. `assembleDebug` and
  `assembleRelease` passed. The base ran 4174 tests; this adds 33 and removes the
  one MuPDF-only test.
- Attempt 1 also failed `packageRelease` with no cause printed and a Compose
  timeout in `Brief3caScreenTest`; neither recurred on the rerun, so both read as
  runner flakiness. If `packageRelease` fails again, look there first.

The "CI" workflow's macOS lint job (run 49369636229) never got a runner, twice
("not acquired by Runner"); it does not build `android/`.
