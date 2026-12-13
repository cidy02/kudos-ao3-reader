# Clean-room process record: PDF text on PDFium

This records how the PDFium-based PDF text layer was written, so its independence from MuPDF can be shown later.
It covers one writer session (an AI agent working alone in a fresh Linux container) on 2026-12-13, times in UTC.
`WRITER-LOG.md` at the top of the repository holds the same facts in the form the spec asks for (sources opened,
downloads with checksums, spec gaps, and the project and notice changes still to make).

## Rules the writer worked under

From the coordinator's brief and `docs/clean-room/pdf-pdfium-spec.md`:
- Read only the branch `claude/cleanroom-pdf-inputs` (commit 61155fc). No other branch, older commit or git history.
- No project notes, shared files, memory or other conversations of the project.
- Never read MuPDF's source, documentation, headers or bindings; never search the web for MuPDF code; no
  Poppler/Xpdf/GPL PDF code; no MuPDF-based tool for comparison.
- Download only the pinned PDFium packages and check their checksums.
- `KudosMuPDF.h/.m` (Kudos's own code, describing Kudos's paragraph rules) may be read; the spec permits it.
- All example text invented; never open archiveofourown.org.

## What was opened

| Time (UTC) | What | Why |
|---|---|---|
| 03:12:55 | `git clone` of `https://github.com/cidy02/kudos-ao3-reader.git`, branch `claude/cleanroom-pdf-inputs` only | inputs |
| 03:12:55 | `README-CLEANROOM.md`, `docs/clean-room/pdf-pdfium-spec.md` | the task |
| 03:13:15 | `kudos-ao3-reader/Reading/KudosMuPDF.h`, `KudosMuPDF.m` | Kudos's paragraph rules and thresholds (permitted by the spec) |
| 03:13–03:20 | On the inputs branch: `KudosTests/*.swift` (six PDF test files), `Services/PDFWorkConverter.swift`, `Services/PDFParagraphRepair.swift`, `Services/ImportedDocumentConverter.swift`, `Kudos-Bridging-Header.h` | callers to rename, behaviour the Swift tests expect, converter version |
| 03:15 | Downloads from `https://github.com/bblanchon/pdfium-binaries/releases/download/chromium%2F8206/` (five packages, checksums below) | PDFium, pinned |
| 03:15:34 | PDFium public headers in those packages (`include/*.h`) | the API |
| 03:32 | `pdfium-linux-x64.tgz` again, fetched by `Tests/pdf-layout/Makefile` (checksum verified by the Makefile) | testing the Makefile |
| 03:36 | The four Apple packages again, fetched by `Scripts/fetch-pdfium.sh` in a scratch copy (checksums verified by the script; a deliberately wrong checksum was also tried and refused) | testing the script |
| 03:36 | `Scripts/verify.sh`, `.github/workflows/unsigned-ipa.yml`, `Legal/ThirdPartyNotices.txt`, `Settings/AboutView.swift` on the inputs branch | build scripts to update, notices to list |
| 03:37 | First lines of each licence file in the PDFium package (`LICENSE`, `licenses/*`), and the GPL passage in `licenses/icu.txt` | notice list |

| 03:38 | `git push` of `claude/cleanroom-pdf-work` to the same repository (push access granted to the session first; the writer did not clone or fetch any other branch to do it) | delivery |

Nothing else was opened: no other branch or commit, no MuPDF material of any kind, no web search, no project notes.
The only programs used besides the pinned PDFium were the container's own tools (clang, gcc, python3, make,
LibreOffice for one optional test, llvm-lipo/llvm-install-name-tool/llvm-otool to test the framework script).

## Downloads

All from `https://github.com/bblanchon/pdfium-binaries/releases/download/chromium%2F8206/` (PDFium 161.0.8206.0).

| Package | sha256 | Check |
|---|---|---|
| pdfium-ios-device-arm64.tgz | ad59aa2301ce0d893b12007cbdb879b44f188d15ffeed147f6175cd2439b1819 | matches spec |
| pdfium-ios-simulator-arm64.tgz | 06c0c330f1d430d9d71a8cc8e471af86306f74415e1a052f6255198c1f2298b5 | matches spec |
| pdfium-ios-simulator-x64.tgz | fc69914ce778d5cfa82d83068de44edea5c25f1f071ba520e415ed206192ccf8 | matches spec |
| pdfium-linux-x64.tgz | d9a0530e58ba813240eb699ad47c1c699e4dd6f967941b4a76ca1e9e61f38d89 | matches spec |
| pdfium-mac-univ.tgz | e10ba3e47c70dbd9d16f087d132568d543d3bc8bf243136e66aa853323318bbf | new; recorded here and in `Scripts/fetch-pdfium.sh` |

## How the work went

1. **Probing PDFium (03:15–03:18).** Small throwaway C programs (kept outside the repository) over PDFs made by the
   writer's own Python generator, to learn what PDFium reports: it keeps content-stream order; it inserts generated
   spaces and `\r\n` after text objects (flagged by `FPDFText_IsGenerated`, no geometry); a space's tight box has no
   height; the loose box spans about 1.125 times the font size around the baseline; base-14 italic fonts carry no
   italic flag, so the name has to be read; `FPDFText_GetFontSize` is the raw `Tf` size, so the effective size is
   that times the square root of the text matrix's determinant; a slanted text matrix shows faked italics; render
   mode 2 is faked bold; `FPDF_PageToDevice` handles `/Rotate` and the crop box.
2. **`KudosPDFLayout.h/.c` (03:16–03:20)**: PDFium to a per-page model (characters, lines, blocks, vector boxes).
3. **`KudosPDFParagraphs.h/.c` (03:20–03:27)**: Kudos's paragraph rules from `KudosMuPDF.m`, rewritten in portable C
   over that model, with every threshold kept.
4. **Tests (03:28–03:33)**: `kpl_dump.c`, a PDF writer, a generator with one PDF per requirement plus the paragraph
   rules, a Python harness with expected outputs, a C unit test over hand-built pages, a Makefile. Two layout
   defects the tests found were fixed (below).
5. **`KudosPDFText.h/.m`, Swift renames, converter bump (03:33–03:35).**
6. **`Scripts/fetch-pdfium.sh`, `verify.sh`, workflows (03:35–03:37).**
7. **This record and `WRITER-LOG.md`.**

## What was written, and why

- `kudos-ao3-reader/Reading/KudosPDFLayout.h/.c` (new, portable C11). Opens a document, loads each page under one
  global lock (PDFium is not thread-safe), and fills: characters in stream order with code point, box, effective
  size, baseline, style flags and font; lines and blocks built from geometry; vector boxes with an `isRectangle`
  flag. Coordinates are top-left with y down, from an affine map derived from `FPDF_PageToDevice`. A page PDFium
  cannot load comes back empty with an error code; one bad page never fails the document.
  - *Boxes:* horizontal extent from the tight box when it is sane, else the loose box, else the origin plus half an
    em; vertical extent from the loose box (font, not ink) when sane, else from the baseline and size. A box with
    right < left, a non-finite value or an absurd width is rebuilt and flagged, so it cannot stretch a line.
  - *Lines:* a character continues the line when it shares the baseline (or is a smaller super/subscript within
    about half the size) and does not step back left by more than 0.2 em; otherwise a new line starts. Order is never
    changed. PDFium's generated spaces and line breaks are hints only: a generated break is believed only when the
    next character is more than 3 em further right. A space is added for a real gap.
  - *Blocks:* from baselines and font size, never ink. The in-paragraph pitch (baseline step / size) is measured per
    page as the lowest well-populated cluster of steps, falling back to a document pitch sampled from up to 12 pages,
    then 1.25. A new block starts on: a whitespace-only line, a pitch beyond the measured pitch plus
    max(0.2, 0.15 × pitch), a backward or overlapping baseline step, a size change over 15%, no horizontal overlap,
    a change between centered and not centered, or a first-line indent of at least 0.9 em.
- `kudos-ao3-reader/Reading/KudosPDFParagraphs.h/.c` (new, portable C11). The rules from `KudosMuPDF.m`, with the
  same thresholds: block-to-paragraph joins (space, or `\n` for deliberate short lines), word-hyphen test, page
  measure (p90), centered single lines, margin bands (6.5% top, 8% bottom) and margin page numbers, drawn rules as
  `* * *` (height ≤ 4, width tests, 12 pt edge, vertical-stroke and text-crossing tests, 6 pt dedupe), rules split
  inside a block, top header / bottom footer gaps excluded, drawn things and text in a gap excluded, edge blank
  paragraphs, the document passes (larger-than-body at 1.12 × median line height; gap breaks at 2.2 × median gap and
  2 line heights, 0.85 × for edge blanks; at least 3 gaps), style runs merged across single spaces and trimmed.
  Output is UTF-16 with UTF-16 ranges so it matches `NSString` (and Java `String`) indexing.
- `kudos-ao3-reader/Reading/KudosPDFText.h/.m` (new). Same public interface as `KudosMuPDF.h` (`KudosPDFBlock` and
  the three class methods with the same Swift names), as a thin wrapper converting the C output to Foundation types.
- `KudosMuPDF.h/.m` deleted; `Kudos-Bridging-Header.h`, `PDFWorkConverter.swift` and three test files renamed to
  `KudosPDFText`; `ImportedDocumentConverter.converterVersion` 11 → 12, since line and block grouping changed.
- `Scripts/fetch-pdfium.sh` (new): downloads the four Apple packages, checks sha256, builds
  `Vendor/PDFium.xcframework` (device; simulator arm64+x86_64 merged with lipo; macOS framework wrapped around the
  universal dylib with a new install name) with headers and licences inside, plus `Vendor/PDFium/include` and
  `Vendor/PDFium/licenses`. Uses `xcodebuild -create-xcframework` on a Mac and writes the same layout by hand
  elsewhere. Skips when already built.
- `Scripts/verify.sh` and `.github/workflows/unsigned-ipa.yml`: MuPDF steps replaced by `fetch-pdfium.sh`.
- `.github/workflows/pdf-layout.yml` (new): runs the Linux tests on pushes that touch the C layer or its tests.
- `Tests/pdf-layout/` (new): see Tests below.

## Decisions taken where the spec left room

1. **Rules in C, not Objective-C.** The spec asks for `KudosPDFText.m` to run the rules; they live in
   `KudosPDFParagraphs.c` instead, called by `KudosPDFText.m`, so the Linux tests exercise exactly the shipped
   rules and Android can call them through JNI. The Objective-C interface is the one the spec names.
2. **Class name** `KudosPDFText`, matching the file name; `KudosPDFBlock` keeps its name, so `PDFParagraphRepair`
   needs no change.
3. **Block thresholds are new.** `KudosMuPDF.m` relied on MuPDF's own blocks, whose rules the writer never saw; the
   block rules above were designed from the spec's requirements and the Swift tests' geometry (16 pt line step and
   40 pt paragraph step for 12–13 pt text) and checked on the test PDFs.
4. **A single straight axis-aligned stroke counts as a rectangle**, since rules are often drawn as stroked lines.
   Vector boxes include stroke width. Images are not reported; no rule used them.
5. **The old 31-character font-name workarounds were not carried over**; PDFium returns full font names.
6. **PDFium's U+0002 line-end hyphen is reported as `-`**, as drawn, so the word-hyphen rule sees it.
7. **A letter with a zero-width box gets a nominal half-em**, so the next letter's gap is not read as a space.
8. **Whitespace-only lines are kept as lines and blocks** (the edge blank-paragraph rule needs them); other lines
   are trimmed. `linesPerPage` keeps every non-empty line, as before.
9. **A page whose contents are missing** loads in PDFium as an empty page without an error; only a page PDFium
   refuses to load carries `KPL_ERR_PAGE`.
10. **Text running vertically on the displayed page** (not upright after `/Rotate`) is not specially grouped; the
    test uses an upright landscape page. Noted as a limitation.
11. **Record path.** The brief names `docs/cleanroom/pdf-process-record.md`; the spec's own folder is
    `docs/clean-room/`. The brief's path was used.
12. **macOS slice** is native macOS (minimum 13.0, from the dylib's load commands). If Kudos's Mac build is Mac
    Catalyst, this slice will not link and a Catalyst build of PDFium is needed; the writer could not check.

## Tests and results

- `make -C Tests/pdf-layout test` (clang, `-Wall -Wextra -Wpedantic -Wshadow -Wconversion -Wstrict-prototypes
  -Werror`, PDFium headers as system headers): builds warning-free; C unit tests 36 checks, 0 failures; PDF
  harness 17 cases, 0 failures (one PDF per requirement 1–5, drawn-rule and gap scene breaks, edge blank paragraph,
  margin page numbers, verse and hyphen, font and faked styles, centered larger headings, rotation and crop box, a
  document with a bad page, a missing file and a non-PDF).
- `make -C Tests/pdf-layout libreoffice`: two LibreOffice-written PDFs (spaced and indented paragraphs, embedded
  subset fonts): 0 failures.
- `KudosPDFLayout.c` and `KudosPDFParagraphs.c` also build warning-free with gcc `-Wall -Wextra`.
- Defects the tests found and fixed: zero-width letters were split by spaces; the line-end hyphen came out as
  U+0002.
- `Scripts/fetch-pdfium.sh` ran on Linux in a scratch directory: checksums verified, simulator and macOS binaries
  universal, macOS install name rewritten, second run skipped; a wrong checksum was refused.

**Not run here:** anything needing a Mac — the Xcode build, the Swift test suite (`KudosTests`), `xcodebuild
-create-xcframework`, and code signing. `KudosPDFText.m` was only syntax-checked with clang against a minimal
stand-in Foundation header written for the check. The expected outputs of the Swift PDF tests may need updating
where line or block grouping changed; that has to be seen on a Mac.
