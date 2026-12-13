# Clean-room records

Kudos replaced three pieces of code in December 2026 so that none of it depends on, or is derived from,
copyleft code it does not own: the PDF engine (MuPDF, AGPL-3.0, replaced by PDFium plus Kudos's own layout code),
the editor's AO3 cleaning code in editor-core (earlier a port of otwarchive's GPL Ruby), and the word counter.

Each piece was written by a separate writer that saw only a behaviour-only spec and the inputs listed in its record,
never the code being replaced.

| Piece | Spec | Process record | Writer log |
|---|---|---|---|
| PDF engine | specs/pdf-pdfium-spec.md | pdf-process-record.md | pdf-writer-log.md |
| Editor cleaning code | specs/editor-v2-spec.md | editor-process-record.md | editor-writer-log.md |
| Word counter | specs/word-counter-spec.md | wordcounter-process-record.md | wordcounter-writer-log.md |

`pdfium-xcodeproj.patch` is the Xcode project change for PDFium (MuPDF.xcframework to PDFium.xcframework, an
Embed Frameworks phase, and the header path). It is kept as a patch because another task owns the project file.

These records describe how the code was written. They are not a legal opinion.
