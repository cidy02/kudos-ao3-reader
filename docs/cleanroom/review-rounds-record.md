# Adversarial review rounds: who changed the clean-room files, and what they had seen

After the clean-room writers finished (2026-12-13), the branch `claude/rd-license-cleanroom` went through rounds of
adversarial review from 2026-12-14 (rounds 1 and 2) to 2026-12-16 (rounds 3 to 13), at the owner's request ("you
can use adversarial review subagents with fresh context to find bugs and inaccuracies in your code. until you can't
find any other"). Each round had separate
fresh-context reviewer sessions, which reported findings and edited nothing, then separate fixer sessions, which
edited the code. The coordinating session (the license thread) committed the results. No reviewer or fixer was the
original writer of the file it touched.

Every reviewer and fixer prompt carried the same rules as the writers had:

- PDF: never read MuPDF source; never look at old contents of the deleted files (`KudosMuPDF.*`,
  `build-mupdf.sh`, `PDF_ENGINE_MUPDF.md`). Work from `specs/pdf-pdfium-spec.md`, the current clean-room code,
  PDFium's public API and their own test PDFs.
- Editor and word counter: never read `editor-core/test/golden/generate/upstream/` or any otwarchive source (its
  LICENSE file only, to state its licence), and never read versions of `src/{clean,sanitize,paragraph-maker,
  addressable}.ts`, `src/words/index.ts` or `AO3WordCounter.swift` from before this branch. Work from
  `specs/editor-v2-spec.md`, the goldens and the current code.
- Read Aloud: never read eSpeak or espeak-ng source.
- Never open archiveofourown.org.

Each fixer reported what it read, except the round 3 PDF fixer (see its row). Summary:

| Round | Area | Fixer read | Clean-room files changed |
|---|---|---|---|
| 1 | PDF | spec, `PDF_ENGINE_PDFIUM.md`, current `KudosPDFLayout.*`, `KudosPDFParagraphs.*`, `KudosPDFText.*`, `Tests/pdf-layout`, the reviewer's repro PDFs | `KudosPDFLayout.c/.h`, `KudosPDFParagraphs.c` |
| 1 | Editor | spec, goldens, current `editor-core/src`, otwarchive's LICENSE file | `clean.ts`, `sanitize.ts`, `paragraph-maker.ts`, `ruby.ts` |
| 2 | PDF | spec, `PDF_ENGINE_PDFIUM.md`, current layout files (and this branch's own earlier versions of them, to build a "before" binary), `Tests/pdf-layout`, the reviewer's repros | `KudosPDFLayout.c/.h` |
| 2 | Editor | current `editor-core/src` files it changed, `docs/cleanroom` records, headings of section 6 of `docs/audits/editor-clean-room-record.md` on `claude/rd-license-editor` | `paragraph-maker.ts`, `addressable.ts` (one regex), new `scan.ts`, `html5.ts` |
| 3 | PDF | same rules; the session hit a usage limit before reporting, so its read list is not recorded. Its edits were checked afterwards by the coordinating session (tests, sanitizers, the reviewer's repros) | `KudosPDFLayout.c/.h`, `KudosPDFParagraphs.c` |
| 3 | Editor | current `src/{clean,paragraph-maker,serialize,sanitize,load}.ts`, `src/paste/index.ts` (part), `scripts/bundle.ts` (head), the tests it changed, `test/golden/make-corpus.ts`, the spec and README sections it edited | `clean.ts`, `paragraph-maker.ts`, `sanitize.ts` |
| 4 | PDF | current `KudosPDFLayout.c/.h`, `KudosPDFParagraphs.c` (parts), `Tests/pdf-layout` sources, `PDF_ENGINE_PDFIUM.md` (Columns), the reviewer's repro generators, and a copy of this branch's previous `KudosPDFLayout.c` the reviewer built for comparison | `KudosPDFLayout.c` |
| 4 | Editor | the coordinating session fixed it: current `load.ts`, `sources.ts`, `serialize.ts`, `clean.ts` (head), the README section it edited | none (`load.ts` and `sources.ts`, which are not clean-room files, keep spacer text on load) |
| 5 | PDF | current `KudosPDFLayout.c/.h`, `KudosPDFParagraphs.c/.h` (margin band and page-number parts), `Tests/pdf-layout` sources, `PDF_ENGINE_PDFIUM.md` (Columns), `REVIEW-LATER.md`, `PDFParagraphRepair.swift` (edge page-number and header removal), the previous commit's layout and test files, the reviewer's repro scripts | `KudosPDFLayout.c/.h`, `KudosPDFParagraphs.c` |
| 5 | Editor | the coordinating session: current `src/editor/editor.ts` (snapshot, verifySwitch), `src/editor/verify.ts` (part), `src/index.ts`, `sources.ts`, `load.ts`, `ruby.ts` (one export), the R1 tests | none (`editor.ts`, `index.ts`, `sources.ts`, `load.ts`: no R1 byte-for-byte hand-back when the loaded text holds the marker) |
| 6 | PDF | the coordinating session fixed it: current `KudosPDFLayout.c/.h`, `KudosPDFParagraphs.c` (none of the paragraph files changed), `Tests/pdf-layout` sources, `PDF_ENGINE_PDFIUM.md` (Columns), the reviewer's repro PDFs and its proposed diff to `KudosPDFLayout.c` | `KudosPDFLayout.c` |
| 6 | Editor | the coordinating session: this branch's round 4 versions of `editor.ts`, `index.ts` and the R1 tests (restored), current `sources.ts`, `load.ts`, `unit.test.ts`, README section S5 | none (round 5's R1 change reverted; `sources.ts` drops its `originalIsSafe` flag) |
| 7 | PDF | the coordinating session fixed it: current `KudosPDFLayout.c`, `Tests/pdf-layout` sources, `PDF_ENGINE_PDFIUM.md` (Columns), `REVIEW-LATER.md`, the reviewer's repro PDFs and their outputs, and round 6's repro PDFs | `KudosPDFLayout.c` |
| 7 | Editor | the coordinating session: current `test/props.test.ts`, the round 5 version of its R1 test (one input restored), README section S5, `REVIEW-LATER.md` item 37, the reviewer's report on the app's save paths | none (a test and docs only) |
| 8 | PDF | the coordinating session fixed it: current `KudosPDFLayout.c`, `Tests/pdf-layout` sources, `PDF_ENGINE_PDFIUM.md` (Columns), `REVIEW-LATER.md`, the reviewers' repro PDFs (Word and LibreOffice headers on tab stops) and their outputs, and earlier rounds' repro PDFs | `KudosPDFLayout.c` |
| 9 | PDF | the coordinating session: current `KudosPDFLayout.c` (running-head comments only), `Tests/pdf-layout` sources, `PDF_ENGINE_PDFIUM.md` (Columns), `REVIEW-LATER.md`, the reviewers' reports and repro PDFs, and this branch's round 7 `KudosPDFLayout.c` (built for comparison) | `KudosPDFLayout.c` (comments only) |
| 10 | PDF | the coordinating session fixed it: current `KudosPDFLayout.c`, `KudosPDFParagraphs.c`, `Tests/pdf-layout` sources, `PDF_ENGINE_PDFIUM.md`, `REVIEW-LATER.md`, the reviewer's repro generators (LibreOffice documents it wrote itself) and their PDFs and outputs, and PDFium's character dump of them | `KudosPDFLayout.c` (control characters, drop caps, paragraph starts beside an initial), `KudosPDFParagraphs.c` (line joins, scene breaks above headings), `Tests/pdf-layout` |
| 11 | PDF | the coordinating session fixed it: current `KudosPDFLayout.c`, `KudosPDFParagraphs.c`, `Tests/pdf-layout` sources, `PDF_ENGINE_PDFIUM.md`, `REVIEW-LATER.md`, the reviewers' repro generators (LibreOffice documents and hand-written PDFs they wrote themselves) and their PDFs and outputs, PDFium's character dump of them, and this branch's round 10 build (for comparison) | `KudosPDFLayout.c` (drop caps, kashida, hyphen map, one-line paragraphs), `KudosPDFParagraphs.c` (centred lines, line joins, scene breaks in indent-only documents), `Tests/pdf-layout` |
| 12 | PDF | the coordinating session fixed it: current `KudosPDFLayout.c`, `KudosPDFParagraphs.c`, `Tests/pdf-layout` sources, `PDF_ENGINE_PDFIUM.md`, `REVIEW-LATER.md`, the reviewers' repro generators (LibreOffice documents and hand-written PDFs they wrote themselves) and their PDFs and outputs, PDFium's character dump of them, and this branch's round 10 and 11 builds (for comparison) | `KudosPDFLayout.c` (kashida limits, one-line paragraphs beside a drop cap), `KudosPDFParagraphs.c` (centred lines in a column, line joins, headings and blank lines in scene breaks), `Tests/pdf-layout` |
| 13 | PDF | the coordinating session fixed it: current `KudosPDFLayout.c`, `KudosPDFParagraphs.c`, `Tests/pdf-layout` sources, `PDF_ENGINE_PDFIUM.md`, `REVIEW-LATER.md`, the reviewers' repro generators (LibreOffice documents and hand-written PDFs they wrote themselves) and their PDFs and outputs, PDFium's character dump of them, this branch's round 12 build (for comparison), and 40 generated LibreOffice books with known paragraphs (old against new) | `KudosPDFLayout.c` (lam-alef order, kashida runs, stray spaces, drop caps, inset quotes, one-line paragraphs, the page's paragraph indent edge), `KudosPDFParagraphs.c` (line joins, footers and blank lines in scene breaks), `Tests/pdf-layout` |
| 14 | PDF | the coordinating session fixed it: current `KudosPDFLayout.c`, `KudosPDFParagraphs.c`, `Tests/pdf-layout` sources, `PDF_ENGINE_PDFIUM.md`, `REVIEW-LATER.md`, the reviewers' repro generators (LibreOffice documents and hand-written PDFs they wrote themselves) and their PDFs and outputs, PDFium's character dump of them, this branch's round 13 build (for comparison), and 40 generated LibreOffice books with known paragraphs (old against new) | `KudosPDFLayout.c` (paragraph indent edge at wide line spacing, quotes set in by the indent, wrapped last words, right-to-left brackets and scripts, ellipses, negative font sizes, accented and figure drop caps), `KudosPDFParagraphs.c` (line joins, scene breaks beside quotes set in by the indent), `Tests/pdf-layout` |
| 15 | PDF | the coordinating session fixed it: current `KudosPDFLayout.c`, `KudosPDFParagraphs.c`, `Tests/pdf-layout` sources, `PDF_ENGINE_PDFIUM.md`, `REVIEW-LATER.md`, the reviewers' repro generators (LibreOffice documents and hand-written PDFs they wrote themselves) and their PDFs and outputs, PDFium's character dump of them, this branch's round 13 and 14 builds and debug and mutant builds of the current files (for comparison), and 40 generated LibreOffice books with known paragraphs (old against new) | `KudosPDFLayout.c` (drop caps after spaces, right-to-left brackets by page vote, left-inset wraps, lone numbers under a one-line paragraph, Type 3 fonts mirrored at a negative size, two-character kashida strokes), `KudosPDFParagraphs.c` (page line gap, dialogue lines, scene breaks beside quotes set in by the indent, capitals broken across lines), `Tests/pdf-layout` |

None of the fixers whose reads are recorded opened MuPDF, otwarchive code, the pre-branch versions of the rewritten
files, or AO3; the round 3 PDF fixer had the same rules in its prompt, but its reads are not recorded.

Findings that were left open are in `REVIEW-LATER.md` ("From the adversarial review").
