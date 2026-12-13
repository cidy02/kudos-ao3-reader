# PDF engine: PDFium

Kudos reads PDF text through PDFium (BSD 3-Clause), using the prebuilt binaries from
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
The process record is `docs/cleanroom/pdf-process-record.md`.

## Tests

- `Tests/pdf-layout/`: C tests of the layout code against generated PDFs, run on Linux with `make test`
  (and `make libreoffice` for PDFs exported by LibreOffice). `.github/workflows/pdf-layout.yml` runs them in CI.
- `KudosTests/PDFConversionQualityTests.swift`, `PDFConversionT579fTests.swift`, `PDFStyledTextTests.swift`,
  `PDFParagraphRepairTests.swift`: the app-level tests, run with Xcode.

## Licences

The PDFium framework carries its own `LICENSE` and `licenses/` folder for every component built into it
(FreeType, libjpeg-turbo, OpenJPEG, libpng, zlib, ICU, HarfBuzz, Little CMS and others, all permissive).
`Legal/ThirdPartyNotices.txt` lists them with the FreeType and IJG credit lines those licences ask for.
