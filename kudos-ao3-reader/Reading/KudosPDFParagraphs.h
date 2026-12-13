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

/// One entry per page, each holding that page's paragraph blocks with UTF-16 italic and bold runs.
/// Returns NULL when the document cannot be opened, with `error` set.
KPPDocument *kpp_styled_paragraphs(const char *path, KPLError *error);

/// One entry per page, each holding that page's lines (blocks with no styling, one per line).
KPPDocument *kpp_lines(const char *path, KPLError *error);

void kpp_document_free(KPPDocument *document);

// Incremental form, so tests can run the rules over pages they built by hand.
typedef struct KPPBuilder KPPBuilder;
KPPBuilder *kpp_builder_new(void);
/// Adds the next page. Returns KPL_OK or KPL_ERR_MEMORY.
KPLError kpp_builder_add_page(KPPBuilder *builder, const KPLPage *page);
/// Finishes the document (document-wide heading and scene-break passes) and frees the builder.
KPPDocument *kpp_builder_finish(KPPBuilder *builder);

/// Lines of one page (for kpp_lines and tests). Returns KPL_OK or KPL_ERR_MEMORY.
KPLError kpp_page_lines(const KPLPage *page, KPPPage *out);

#ifdef __cplusplus
}
#endif

#endif
