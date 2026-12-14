# Kudos PDF import on PDFium: specification for a clean-room writer

Spec author: the Kudos licence thread (Claude), 2026-12-13. Neither the author nor the writer has read MuPDF's
source, and the writer must keep it that way.

## Goal

Kudos turns a PDF (usually a fanfic exported by calibre, FanFicFare or a browser's print-to-PDF) into an EPUB.
Today the PDF is read through MuPDF (AGPL). Replace MuPDF with PDFium (BSD-3-Clause / Apache-2.0, Chrome's PDF
engine), so that no copyleft code is involved, while the converter gets the same results it gets today. The
paragraph rules are Kudos's own and stay; only the layer under them changes. PDFium also runs on Android, so
the layout code should be portable C that a later Android build can call through JNI.

## Rules for the writer

- Read only the files you were given and PDFium's public headers and docs. Never look for, download or read
  MuPDF's source, its documentation or its bindings (PyMuPDF and the like), and do not use any MuPDF-based tool
  to compare output. Also no Poppler, Xpdf or other GPL PDF code.
- You may read `kudos-ao3-reader/Reading/KudosMuPDF.h` and `KudosMuPDF.m`: they are Kudos's own code (the
  paragraph rules you are porting). They call MuPDF's API; this spec explains what those calls provide, so you
  don't need MuPDF's docs.
- Never open archiveofourown.org or any AO3 page. Every test PDF you make holds invented text.
- Keep `WRITER-LOG.md`: every web page and file outside your inputs that you opened, and every download with its
  sha256.
- Start each new source file with:
  `// Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.`
- Push only to the branch you were given. Do not edit `AO3_App_OpenSource.xcodeproj/project.pbxproj` or
  `TASKS.md`; list the project changes needed instead (another task owns the project file).

## PDFium to use

bblanchon/pdfium-binaries, release `chromium/8206` (PDFium 161.0.8206.0), from GitHub releases:

| Package | sha256 |
|---|---|
| pdfium-ios-device-arm64.tgz | ad59aa2301ce0d893b12007cbdb879b44f188d15ffeed147f6175cd2439b1819 |
| pdfium-ios-simulator-arm64.tgz | 06c0c330f1d430d9d71a8cc8e471af86306f74415e1a052f6255198c1f2298b5 |
| pdfium-ios-simulator-x64.tgz | fc69914ce778d5cfa82d83068de44edea5c25f1f071ba520e415ed206192ccf8 |
| pdfium-linux-x64.tgz (tests only) | d9a0530e58ba813240eb699ad47c1c699e4dd6f967941b4a76ca1e9e61f38d89 |
| pdfium-mac-univ.tgz | not yet recorded: download, record its sha256 in the log and the script |

The iOS packages hold PDFium as a dynamic library in two forms, a bare `lib/libpdfium.dylib` and a framework
`lib/pdfium.framework` (the one Kudos embeds), built for deployment target 17.0 with no V8 and no XFA, plus
`include/`, PDFium's licence files under `licenses/` and a top-level `LICENSE` that is pdfium-binaries' own MIT
licence. *(Corrected 2026-12-14: this line first said the packages hold only `lib/libpdfium.dylib`.)*

## What the old layer provided, in plain words

For each page, MuPDF handed Kudos:
- **Text blocks in reading order.** A block is what a reader sees as one paragraph (or one heading, or one
  page-number line). Each block has a bounding box.
- **Lines inside each block,** top to bottom, each with a bounding box.
- **Characters inside each line,** left to right, each with its Unicode code point, its box, its font size, its
  font's name and whether the font is italic or bold (from the font's flags, plus a separate "drawn bold" flag
  for text faked bold by stroking).
- **Vector drawings** (filled or stroked paths) as bounding boxes, each marked whether it was a plain rectangle.
  Images were not reported.
- Coordinates in points with the origin at the page's top-left and y growing downward, and the page's box.

`KudosMuPDF.m` reads only those things. Reproduce them from PDFium, then run the same rules over them.

## What to build

1. **`kudos-ao3-reader/Reading/KudosPDFLayout.h` / `.c`** (portable C11, no Apple frameworks): opens a PDF with
   PDFium and returns, per page, the model above. Suggested sources in PDFium: `fpdf_text.h` for characters
   (Unicode, char box and loose box, font size, font name and flags, font weight, whether a character was
   generated), `fpdf_edit.h` page objects of type path (bounds; whether a path is a rectangle; recurse into form
   objects with their matrices), and `FPDF_PageToDevice` or the page box and rotation for converting to top-left
   coordinates. Lines and blocks you build yourself; see "Requirements" below. Every PDFium failure (unopenable
   document, password, bad page) returns an error the caller can see; one bad page is an empty page, not a failed
   document.
2. **`kudos-ao3-reader/Reading/KudosPDFText.h` / `.m`** (Objective-C): the same public interface as
   `KudosMuPDF.h` (`KudosPDFBlock`, and the three class methods with the same Swift names
   `paragraphsPerPage(forPDFAtPath:)`, `styledParagraphsPerPage(forPDFAtPath:)`,
   `linesPerPage(forPDFAtPath:)`), implemented by running the rules from `KudosMuPDF.m` over KudosPDFLayout's
   model with every threshold unchanged. Then update the Swift callers and the bridging header to the new names,
   and delete `KudosMuPDF.h/.m`.
3. **`Scripts/fetch-pdfium.sh`**: downloads the pinned packages above, checks each sha256, and builds
   `Vendor/PDFium.xcframework` (gitignored, never committed) with iOS device, iOS simulator (arm64 + x86_64 in
   one slice) and macOS slices, as dynamic frameworks with the PDFium licence files inside. Replaces
   `Scripts/build-mupdf.sh`; update `Scripts/verify.sh` and `.github/workflows/unsigned-ipa.yml` to call it.
4. **Linux tests** (`Tests/pdf-layout/`, built with a Makefile against `pdfium-linux-x64`): a C test program that
   runs KudosPDFLayout plus a C or Python harness for the paragraph rules' outputs, over test PDFs you generate
   (LibreOffice and headless Chromium are fine) from invented text. Commit the generators and expected outputs,
   not the PDFs.
5. **A short list** of the Xcode project changes needed (framework embedding, header search paths, removing
   MuPDF) and of the notices to change (`Settings/AboutView.swift`, `Legal/ThirdPartyNotices.txt`).

## Requirements for lines and blocks

These come from real defects Kudos hit when it last built paragraphs from per-character data (Apple's PDFKit).
Each needs a test PDF that would catch it:
1. A paragraph's lines stay one block; every line does not become its own paragraph.
2. No letters are lost: characters whose box has zero height or width still count (use the loose box or the
   font size when the tight box is degenerate).
3. Paragraph boundaries don't depend on glyph ink height; a normal line gap and a paragraph gap must be told
   apart reliably (use baselines and font size, not ink).
4. One bad box (for example a trailing glyph whose right edge is left of its left edge) must not wreck a page
   measurement; ignore or repair degenerate boxes.
5. **Text is never moved out of reading order.** Characters keep the order the PDF's text stream gives unless
   geometry proves otherwise, and two lines are never glued together because their baselines are close. This one
   matters most: silently relocating prose looks like data loss.

Also: PDFium inserts generated spaces and line breaks; use them as hints but don't trust them blindly. A line is
characters sharing a baseline in one run of reading order; a new block starts where vertical spacing,
indentation or alignment says a new paragraph starts, in the way a reader would see it. Bold and italic must
survive (from font flags, weight and font name). Hyphenated line ends, centered headings, verse lines, page
numbers in the margins and drawn scene-break rules are all handled by the rules in `KudosMuPDF.m`, which need
the line and block boxes to be right.

## Inputs you get

- This spec.
- `kudos-ao3-reader/Reading/KudosMuPDF.h`, `KudosMuPDF.m`, `kudos-ao3-reader/Kudos-Bridging-Header.h`.
- `kudos-ao3-reader/Services/PDFWorkConverter.swift`, `PDFParagraphRepair.swift`,
  `ImportedDocumentConverter.swift` (callers, and the converter version to bump if output changes).
- `KudosTests/PDFStyledTextTests.swift`, `PDFConversionT579fTests.swift`, `PDFConversionQualityTests.swift`,
  `PDFWorkConverterTests.swift`, `PDFParagraphRepairTests.swift`, `PDFCorpusBenchmarkTests.swift`.
- `Scripts/verify.sh` and `.github/workflows/unsigned-ipa.yml` (to update), `Settings/AboutView.swift`,
  `Legal/ThirdPartyNotices.txt` (to list, not edit).

## Done means

- The Linux tests pass, including one test PDF per requirement above.
- The C core compiles warning-free with clang on Linux. The Objective-C and Swift can't be built in your
  container, so keep them simple; they are built on the Mac, where the PDF tests and
  `PDFCorpusBenchmarkTests` (with the owner's private corpus) run on this branch and on the current one and
  the outputs are compared.
- `WRITER-LOG.md` lists what you opened outside your inputs, every download with its sha256, anything in this
  spec that was wrong or missing, and the project-file and notice changes still to make.
