# Clean-room records

Kudos replaced three pieces of code in December 2026 so that none of it depends on, or is derived from,
copyleft code it does not own: the PDF engine (MuPDF, AGPL-3.0, replaced by PDFium plus Kudos's own layout code),
the editor's AO3 cleaning code in editor-core (earlier a port of otwarchive's GPL Ruby), and the word counter.

Each piece was written by a separate writer that saw only a behaviour-only spec and the inputs listed in its record.
No writer saw the copyleft code or a port of it: not MuPDF's source, headers or documentation, not otwarchive's Ruby,
not the old editor-core port and not the old word counter. One input is Kudos's own code that was being replaced: the
PDF writer read `KudosMuPDF.h` and
`KudosMuPDF.m`, Kudos's wrapper around MuPDF that held Kudos's paragraph rules and thresholds, which its spec permits
(pdf-process-record.md, "What was opened", 03:13:15). Its paragraph rules were rewritten in C from that file with the
same thresholds; `KudosMuPDF.h/.m` were then deleted.

| Piece | Spec | Process record | Writer log |
|---|---|---|---|
| PDF engine | specs/pdf-pdfium-spec.md | pdf-process-record.md | pdf-writer-log.md |
| Editor cleaning code | specs/editor-v2-spec.md | editor-process-record.md | editor-writer-log.md |
| Word counter | specs/word-counter-spec.md | wordcounter-process-record.md | wordcounter-writer-log.md |

## Clean-room files

The code each writer produced (`.agents/skills/ao3-ground-truth/SKILL.md` refers to this list).

| Piece | Files |
|---|---|
| PDF engine (layout) | `kudos-ao3-reader/Reading/KudosPDFLayout.h`, `KudosPDFLayout.c`, `KudosPDFParagraphs.h`, `KudosPDFParagraphs.c`, `KudosPDFText.h`, `KudosPDFText.m` |
| Editor cleaning code | `editor-core/src/clean.ts`, `sanitize.ts`, `paragraph-maker.ts`, `addressable.ts`, `words/index.ts` |
| Word counter | `kudos-ao3-reader/Models/AO3WordCounter.swift` |

Only these five editor-core files were rewritten clean-room. The rest of `editor-core/src/` (load, build, serializer,
editor, paste cleaner, bridge) was not part of the rewrite. Fixes made later to the clean-room files in nineteen rounds
of adversarial review (2026-12-14 to 2026-12-17), two outside reviews (GPT Astra, 2026-12-18; Gemini Carbon,
2026-12-19), and follow-ups on 2026-12-20 and 2026-12-21 to `KudosPDFLayout.c` (a blank-line gap is not the in-paragraph line
pitch, including on a page beside a double-spaced one; a double-spaced pair beside blank lines keeps the document
pitch; a one-line rotated stamp is not the page's text), and in `PDFParagraphRepair.swift` (a page-number run is
consecutive pages of one form), in the PDF layout files, in `clean.ts`, `sanitize.ts`, `paragraph-maker.ts` and `addressable.ts`, and in
`AO3WordCounter.swift` (round 1: a corrected spec path in its header comment, no code), were made under the same rules
(never open MuPDF, the old port or otwarchive); every fixer whose reads are recorded kept to them, and the round 3 and
round 20 PDF fixers' full reads and the round 1 word counter edit's reads are not recorded. Who made each change and
what they read is in `review-rounds-record.md`.

Two Xcode project changes were written as patches and then applied to `AO3_App_OpenSource.xcodeproj` in commit
5806d2a75; the patches stay here as the record of what changed:

- `pdfium-xcodeproj.patch`: PDFium (MuPDF.xcframework to PDFium.xcframework, an Embed Frameworks phase, and the
  header path).
- `tts-onnx-xcodeproj.patch`: Read Aloud's ONNX Runtime engine (the sherpa-onnx package removed, the
  onnxruntime-libs 1.27.1 package's OnnxRuntimeKit product added for iOS, the sherpa-onnx pin dropped from
  `Package.resolved`). It was made against the tree with the PDFium patch already applied. The Read Aloud licence
  check is `tts-licences.md`.

These records describe how the code was written. They are not a legal opinion.
