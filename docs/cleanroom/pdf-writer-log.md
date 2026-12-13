# Writer log: PDF text on PDFium (clean room)

Kept by the clean-room writer as `docs/clean-room/pdf-pdfium-spec.md` asks. The full narrative, with times and the
reasons for each decision, is in `docs/cleanroom/pdf-process-record.md`.

## Opened outside the inputs branch

All times 2026-12-13 UTC.
- 03:15 `https://github.com/bblanchon/pdfium-binaries/releases/download/chromium%2F8206/` — the five packages below.
- 03:15 PDFium public headers inside those packages (`include/*.h`).
- 03:32 `pdfium-linux-x64.tgz` again (Makefile test run; checksum verified).
- 03:36 the four Apple packages again (`Scripts/fetch-pdfium.sh` test run; checksums verified).
- 03:37 the PDFium packages' licence files (`LICENSE`, `licenses/*`), first lines, plus the GPL passage in
  `licenses/icu.txt`.
- Container tools only otherwise. No other web page, branch, commit or project file; no MuPDF material.

## Downloads

| Package | sha256 |
|---|---|
| pdfium-ios-device-arm64.tgz | ad59aa2301ce0d893b12007cbdb879b44f188d15ffeed147f6175cd2439b1819 (matches spec) |
| pdfium-ios-simulator-arm64.tgz | 06c0c330f1d430d9d71a8cc8e471af86306f74415e1a052f6255198c1f2298b5 (matches spec) |
| pdfium-ios-simulator-x64.tgz | fc69914ce778d5cfa82d83068de44edea5c25f1f071ba520e415ed206192ccf8 (matches spec) |
| pdfium-linux-x64.tgz | d9a0530e58ba813240eb699ad47c1c699e4dd6f967941b4a76ca1e9e61f38d89 (matches spec) |
| pdfium-mac-univ.tgz | e10ba3e47c70dbd9d16f087d132568d543d3bc8bf243136e66aa853323318bbf (new; now in `Scripts/fetch-pdfium.sh`) |

## Errors and omissions in the spec

- The iOS packages hold a ready `lib/pdfium.framework` (install name `@rpath/pdfium.framework/pdfium`, minimum iOS
  17.0) as well as `lib/libpdfium.dylib`; the spec mentions only the dylib. The script uses the frameworks.
- `pdfium-mac-univ.tgz` holds only a universal dylib (native macOS, minimum 13.0), no framework; the script wraps it.
  If the app's Mac build is Mac Catalyst rather than native macOS, this slice will not link (not checkable here).
- The brief puts the process record at `docs/cleanroom/` while the spec lives in `docs/clean-room/`; the brief's
  path was used.
- `Scripts/build-mupdf.sh` (to be replaced) and `docs/PDF_ENGINE_MUPDF.md` (referenced by comments) are not on the
  inputs branch, so they could not be removed here.
- The spec asks `KudosPDFText.m` to hold the rules; they are in portable C (`KudosPDFParagraphs.c`) called from it,
  so Linux tests and Android run the same code.

## Xcode project changes still to make (project file not edited, as the spec asks)

1. Remove `Vendor/MuPDF.xcframework` from the app targets (Link Binary With Libraries, Embed Frameworks) and remove
   any MuPDF header search paths or linker flags.
2. Add `Vendor/PDFium.xcframework` to the iOS and macOS app targets: link it, and embed it with Embed & Sign.
3. Add `$(SRCROOT)/Vendor/PDFium/include` to `HEADER_SEARCH_PATHS` for the app targets (the C files include
   `"fpdfview.h"` etc.); adjust if `SRCROOT` is not the repository root.
4. Make sure the app targets compile the new `.c` files (the file-system-synchronized `Reading/` folder should pick
   up `KudosPDFLayout.c` and `KudosPDFParagraphs.c` automatically) with C11 or gnu11.
5. Keep `LD_RUNPATH_SEARCH_PATHS` with `@executable_path/Frameworks` (iOS) and `@executable_path/../Frameworks`
   (macOS) so `@rpath/pdfium.framework` resolves.
6. Delete `Scripts/build-mupdf.sh`; update or delete `docs/PDF_ENGINE_MUPDF.md`; drop `build-mupdf/` from
   `.gitignore` if listed (`Vendor/` is already ignored, per `verify.sh`).
7. Rerun the Swift PDF tests on a Mac and update any expected values that change with the new grouping.

## Notices still to change (not edited here)

- `kudos-ao3-reader/Settings/AboutView.swift`: replace `noticeRow("MuPDF", detail: "AGPL-3.0")` with
  `noticeRow("PDFium", detail: "BSD-3-Clause")`.
- `kudos-ao3-reader/Legal/ThirdPartyNotices.txt`: replace the MuPDF section (including "What this means for Kudos")
  with a PDFium section:
  - PDFium, BSD 3-Clause, "Copyright 2014 The PDFium Authors" (`licenses/pdfium.txt`).
  - Prebuilt by bblanchon/pdfium-binaries, MIT, "Copyright 2014-2025 Benoit Blanchon" (`LICENSE`).
  - Components inside the binary, each with its full text from `Vendor/PDFium/licenses/`: Abseil (Apache-2.0),
    Anti-Grain Geometry 2.3, Dragonbox (Apache-2.0 with LLVM exception, or Boost 1.0), fast_float (MIT), FreeType
    (FreeType Licence: needs a credit line in the documentation), HarfBuzz (Old MIT), Highway (Apache-2.0), ICU
    (Unicode Licence v3; its GPL text covers only build-time autoconf files, not the library), Little CMS,
    libjpeg-turbo (IJG and BSD-3: needs the IJG credit line), OpenJPEG (BSD-2), libpng, LLVM libc (Apache-2.0 with
    LLVM exception), simdutf (MIT), zlib.
  - Check each identification against the licence file before publishing.
