# PDF engine: PDFium

Kudos reads PDF text through PDFium (BSD-3-Clause and Apache-2.0), using the prebuilt binaries from
[pdfium-binaries](https://github.com/bblanchon/pdfium-binaries) tag `chromium/8206` (PDFium 161.0.8206.0).
It replaced MuPDF (AGPL-3.0) in December 2026 so that Kudos has no copyleft PDF dependency.

## Getting the binaries

`Scripts/fetch-pdfium.sh` downloads the iOS device, iOS simulator (arm64 and x86_64) and macOS builds, checks each
sha256 against the pinned values in the script, and assembles `Vendor/PDFium.xcframework` (dynamic frameworks) plus
`Vendor/PDFium/include` (headers) and `Vendor/PDFium/licenses`. `Vendor/` is gitignored; never commit it.
To move to a new PDFium build, change the tag and every checksum in the script together.

## What is Kudos's own code

PDFium only gives characters with their font, size, weight, angle and position. Everything above that is Kudos's
own clean-room code, written from `docs/cleanroom/specs/pdf-pdfium-spec.md` without reading MuPDF:

- `Reading/KudosPDFLayout.c`: characters to lines (baselines, gaps, reading order, rotation and crop handling).
- `Reading/KudosPDFParagraphs.c`: lines to paragraph blocks, scene breaks, centred headings, verse and hyphen joins.
- `Reading/KudosPDFText.m` / `KudosPDFText.h`: the Objective-C bridge the Swift converter calls.

`Services/PDFParagraphRepair.swift` still joins paragraphs split across pages, as before.

## Scripts, direction and odd glyphs

How `KudosPDFLayout.c` treats text that is not plain left-to-right Latin:

- **Characters above U+FFFF** (emoji, mathematical letters) come from PDFium as two indices holding UTF-16
  surrogate halves at one origin. They are joined into one character; a lone half becomes U+FFFD.
- **Fallback-font glyphs.** Word processors draw a glyph the main font lacks (an emoji, a dingbat) after the rest of
  its line, back in a gap left for it. A character on the open line's baseline whose box falls inside the line and
  fits a gap there without covering a neighbouring glyph is put into the line at its place. Anything else that moves
  backwards still starts a new line, as before (so overprinted copies and columns are never glued).
- **Right-to-left text** (Hebrew, Arabic and their presentation forms) arrives in logical order with x decreasing.
  A line holding such a letter may run leftward; the text stays in logical order; gaps are measured in whichever
  direction the next character lies; a line is marked right-to-left when it has more right-to-left than
  left-to-right letters, and a right-to-left paragraph's first-line indent is looked for at the right edge.
- **Chinese and Japanese** (Han, kana, Bopomofo, CJK punctuation, fullwidth and halfwidth forms) never get a space
  between two such characters, inside a line or where wrapped lines join. Hangul is deliberately not in that set:
  Korean spaces its words, and its gaps are measured like any other script's.
- **Word gaps** are measured between the glyphs' advances (PDFium's loose boxes), not their ink, so narrow or round
  glyphs do not look like separate words. A letter-spaced line (median gap between letters clearly above zero) only
  takes a space where the gap is wider than its letter spacing, even where PDFium hints a space between every
  letter.
- **Small caps.** A line's leading is compared with its largest character size (`KPLLine.maxSize`), and a type-size
  change needs both the median and the largest sizes to differ, so small caps lines stay one paragraph.
- **Rotated text.** Each character's direction comes from its text matrix (`FPDFText_GetMatrix`) mapped to the page.
  When most of a page's characters run in one other direction (a landscape page drawn turned without `/Rotate`),
  the whole page is read in that direction. Characters more than about 10 degrees off the page's reading direction
  (a sideways margin stamp, a diagonal watermark) are page furniture: they are marked `KPL_CHAR_ROTATED` and kept out
  of lines and blocks, so they never become paragraphs or set the larger/heading flag. Decision taken on
  2026-12-14: dropping them loses nothing a fanfic reader needs, while grouping them would add blocks in a
  coordinate system the paragraph rules do not understand.
The process record is `docs/cleanroom/pdf-process-record.md`.

## Tests

- `Tests/pdf-layout/`: C tests of the layout code against generated PDFs, run on Linux with `make test`
  (and `make libreoffice` for PDFs exported by LibreOffice). `.github/workflows/pdf-layout.yml` runs them in CI.
- `KudosTests/PDFConversionQualityTests.swift`, `PDFConversionT579fTests.swift`, `PDFStyledTextTests.swift`,
  `PDFParagraphRepairTests.swift`: the app-level tests, run with Xcode.

## Licences

PDFium itself is under BSD-3-Clause and Apache-2.0 (both texts are in the package's `licenses/pdfium.txt`).
The embedded `pdfium.framework` carries that file as its `LICENSE`, pdfium-binaries' MIT licence for its build
scripts as `LICENSE.pdfium-binaries` (the package's own top-level `LICENSE` is that MIT text, not PDFium's), and a
`licenses/` folder with one file for every component built into PDFium (FreeType, libjpeg-turbo, OpenJPEG, libpng,
zlib, ICU, HarfBuzz, Little CMS and others, all permissive). `Legal/ThirdPartyNotices.txt` reproduces PDFium's BSD
text, points to the Apache 2.0 text reproduced in the same file, and lists the components with the FreeType and IJG
credit lines those licences ask for.
