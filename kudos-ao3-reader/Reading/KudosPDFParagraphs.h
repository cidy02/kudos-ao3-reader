// Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.
//
// KudosPDFParagraphs: Kudos's paragraph rules (prose line joins, verse line breaks, margin page numbers, drawn and
// blank-space scene breaks, centered and larger-than-body single lines) run over KudosPDFLayout's model.
// Portable C11; text comes out as UTF-16 so ranges match NSString/Java String indexing exactly.

#ifndef KUDOS_PDF_PARAGRAPHS_H
#define KUDOS_PDF_PARAGRAPHS_H

#include <stddef.h>
#include <stdint.h>

#include "KudosPDFLayout.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    size_t location;  // UTF-16 code units
    size_t length;
} KPPRange;

typedef struct {
    uint16_t *text;
    size_t length;          // UTF-16 code units
    KPPRange *italic;
    size_t italicCount;
    KPPRange *bold;
    size_t boldCount;
    int isCentered;
    int isLargerThanBody;
} KPPBlock;

typedef struct {
    KPPBlock *blocks;
    size_t count;
    size_t capacity;
    KPLError error;         // KPL_OK, or why this page came back empty
} KPPPage;

typedef struct {
    KPPPage *pages;
    size_t pageCount;
} KPPDocument;

/// The scene-break marker emitted for drawn rules and blank-space breaks.
extern const char *const KPPSceneBreakMarker;

/// One entry per page, each holding that page's paragraph blocks with UTF-16 italic and bold runs. A page that cannot
/// be read keeps its slot, empty, with its error (never KPL_ERR_MEMORY).
/// Returns NULL with `error` set when the document cannot be opened, and with KPL_ERR_MEMORY when memory runs out
/// while any of its pages is read, laid out or turned into paragraphs (never a document with pages missing, emptied
/// or cut short).
KPPDocument *kpp_styled_paragraphs(const char *path, KPLError *error);

/// One entry per page, each holding that page's lines (blocks with no styling, one per line). NULL as for
/// kpp_styled_paragraphs, KPL_ERR_MEMORY included.
KPPDocument *kpp_lines(const char *path, KPLError *error);

/// kpp_lines for the first page alone (a document of one page, or of none when the PDF has no pages), without
/// reading the pages after it.
KPPDocument *kpp_first_page_lines(const char *path, KPLError *error);

void kpp_document_free(KPPDocument *document);

// Incremental form, so tests can run the rules over pages they built by hand.
typedef struct KPPBuilder KPPBuilder;
KPPBuilder *kpp_builder_new(void);
/// Adds the next page. Returns KPL_OK or KPL_ERR_MEMORY, which it also returns for a page whose own `error` is
/// KPL_ERR_MEMORY (its layout ran out, so it holds no text that it should). After KPL_ERR_MEMORY the builder has
/// failed: every later add fails too and kpp_builder_finish frees it and returns NULL, so a caller cannot end up with a
/// page emptied or cut short, or later pages in the wrong slots. A page with any other error is added, empty.
KPLError kpp_builder_add_page(KPPBuilder *builder, const KPLPage *page);
/// Finishes the document (document-wide heading and scene-break passes) and frees the builder. Returns NULL when
/// the builder has failed or memory runs out.
KPPDocument *kpp_builder_finish(KPPBuilder *builder);

/// Lines of one page (for kpp_lines and tests). Returns KPL_OK, or KPL_ERR_MEMORY with `out` left empty (also for a
/// page whose own `error` is KPL_ERR_MEMORY).
KPLError kpp_page_lines(const KPLPage *page, KPPPage *out);

#ifdef __cplusplus
}
#endif

#endif
