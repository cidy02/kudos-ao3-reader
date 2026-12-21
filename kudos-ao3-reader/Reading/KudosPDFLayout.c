// Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.
//
// See KudosPDFLayout.h. The file has three parts:
//   1. PDFium access (behind one lock): characters, fonts, vector paths, page geometry.
//   2. kpl_build_layout: characters -> lines -> blocks, from geometry alone. It never reorders characters, except
//      where geometry proves the order: a glyph drawn back into a gap of the open line goes to its place there
//      (kpl_insertion_index), a drop cap joins the start of its paragraph's first line (kpl_join_drop_caps), and
//      on a page read turned, a column whose lines PDFium lists bottom first is put top first
//      (kpl_restore_turned_order).
//   3. Document-level line pitch estimate from a sample of pages.

#include "KudosPDFLayout.h"

#include <float.h>
#include <limits.h>
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

// PDFium's headers declare a few `f()` functions without `void`; keep that out of our warnings.
#if defined(__clang__)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wstrict-prototypes"
#endif
#include "fpdf_edit.h"
#include "fpdf_text.h"
#include "fpdfview.h"
#if defined(__clang__)
#pragma clang diagnostic pop
#endif

// MARK: - Allocation

#ifdef KPP_TESTING
// Tests only: Tests/pdf-layout builds its unit tests with KPP_TESTING defined, so they can make any one allocation
// fail, in this file or in KudosPDFParagraphs.c, which counts through kpl_test_allocation_fails too. Every
// allocation adds one to kpp_test_allocations; the one that brings it to kpp_test_fail_at (when that is not 0) fails.
extern size_t kpp_test_allocations;
extern size_t kpp_test_fail_at;
int kpl_test_allocation_fails(void);
size_t kpp_test_allocations = 0;
size_t kpp_test_fail_at = 0;

int kpl_test_allocation_fails(void) {
    kpp_test_allocations++;
    return kpp_test_fail_at != 0 && kpp_test_allocations == kpp_test_fail_at;
}

static void *kpl_malloc(size_t size) {
    return kpl_test_allocation_fails() ? NULL : malloc(size);
}

static void *kpl_calloc(size_t count, size_t size) {
    return kpl_test_allocation_fails() ? NULL : calloc(count, size);
}

static void *kpl_realloc(void *buffer, size_t size) {
    return kpl_test_allocation_fails() ? NULL : realloc(buffer, size);
}
#else
#define kpl_malloc malloc
#define kpl_calloc calloc
#define kpl_realloc realloc
#endif

// MARK: - Small helpers

int kpl_is_whitespace(uint32_t code) {
    return code == ' ' || code == '\t' || code == '\n' || code == '\r' || code == 0x00A0;
}

/// A digit (European, Arabic-Indic or Extended Arabic-Indic). Numbers run left to right even inside right-to-left
/// text, and are no letter of either direction.
static int kpl_is_digit(uint32_t code) {
    return (code >= '0' && code <= '9') || (code >= 0x0660 && code <= 0x0669) || (code >= 0x06F0 && code <= 0x06F9);
}

int kpl_is_strong_rtl(uint32_t code) {
    if (kpl_is_digit(code)) {
        return 0;  // Arabic-Indic digits sit in the Arabic block but run left to right
    }
    return (code >= 0x0590 && code <= 0x05FF)     // Hebrew
        || (code >= 0x0600 && code <= 0x06FF)     // Arabic
        || (code >= 0x0700 && code <= 0x074F)     // Syriac
        || (code >= 0x0750 && code <= 0x077F)     // Arabic Supplement
        || (code >= 0x0780 && code <= 0x07BF)     // Thaana
        || (code >= 0x07C0 && code <= 0x085F)     // NKo, Samaritan, Mandaic
        || (code >= 0x0860 && code <= 0x08FF)     // Syriac Supplement, Arabic Extended-B and -A
        || (code >= 0xFB1D && code <= 0xFDFF)     // Hebrew and Arabic presentation forms A
        || (code >= 0xFE70 && code <= 0xFEFF)     // Arabic presentation forms B
        || (code >= 0x10800 && code <= 0x10FFF)   // right-to-left scripts of the supplementary plane
        || (code >= 0x1E800 && code <= 0x1EFFF);  // Adlam, Mende Kikakui, Arabic mathematical letters, ...
}

int kpl_is_unspaced_cjk(uint32_t code) {
    return (code >= 0x2E80 && code <= 0x2FDF)     // CJK radicals, Kangxi radicals
        || (code >= 0x3000 && code <= 0x303F)     // CJK symbols and punctuation (ideographic space included)
        || (code >= 0x3040 && code <= 0x30FF)     // Hiragana, Katakana
        || (code >= 0x3100 && code <= 0x312F)     // Bopomofo
        || (code >= 0x31F0 && code <= 0x31FF)     // Katakana phonetic extensions
        || (code >= 0x3400 && code <= 0x4DBF)     // CJK extension A
        || (code >= 0x4E00 && code <= 0x9FFF)     // CJK unified ideographs
        || (code >= 0xF900 && code <= 0xFAFF)     // CJK compatibility ideographs
        || (code >= 0xFF00 && code <= 0xFFEF)     // halfwidth and fullwidth forms
        || (code >= 0x20000 && code <= 0x3FFFF);  // CJK extensions B and later
}

/// A letter of a left-to-right script, for deciding a line's direction (a rough test: Latin, Greek, Cyrillic,
/// Armenian, CJK and Hangul; anything else counts as neither direction).
static int kpl_is_strong_ltr(uint32_t code) {
    return (code >= 'A' && code <= 'Z') || (code >= 'a' && code <= 'z')
        || (code >= 0x00C0 && code <= 0x024F && code != 0x00D7 && code != 0x00F7)
        || (code >= 0x0370 && code <= 0x058F)
        || (code >= 0x1100 && code <= 0x11FF) || (code >= 0xAC00 && code <= 0xD7AF)
        || kpl_is_unspaced_cjk(code);
}

static int kpl_finite(float v) {
    return isfinite(v) ? 1 : 0;
}

static float kpl_maxf(float a, float b) {
    return a > b ? a : b;
}

static float kpl_minf(float a, float b) {
    return a < b ? a : b;
}

static int kpl_compare_float(const void *a, const void *b) {
    float x = *(const float *)a;
    float y = *(const float *)b;
    return (x > y) - (x < y);
}

/// Grows `*buffer` (of `elementSize`-byte items) so it can hold `needed` items.
static int kpl_reserve(void **buffer, size_t *capacity, size_t needed, size_t elementSize) {
    if (needed <= *capacity) {
        return 1;
    }
    size_t newCapacity = *capacity == 0 ? 64 : *capacity;
    while (newCapacity < needed) {
        newCapacity *= 2;
    }
    void *grown = kpl_realloc(*buffer, newCapacity * elementSize);
    if (grown == NULL) {
        return 0;
    }
    *buffer = grown;
    *capacity = newCapacity;
    return 1;
}

static char kpl_ascii_lower(char c) {
    return (c >= 'A' && c <= 'Z') ? (char)(c + ('a' - 'A')) : c;
}

static int kpl_name_contains(const char *name, const char *needle) {
    if (name == NULL || needle == NULL || needle[0] == '\0') {
        return 0;
    }
    size_t needleLength = strlen(needle);
    for (const char *start = name; *start != '\0'; start++) {
        size_t index = 0;
        while (index < needleLength && start[index] != '\0'
               && kpl_ascii_lower(start[index]) == kpl_ascii_lower(needle[index])) {
            index++;
        }
        if (index == needleLength) {
            return 1;
        }
    }
    return 0;
}

static int kpl_name_ends_with(const char *name, const char *suffix) {
    if (name == NULL || suffix == NULL) {
        return 0;
    }
    size_t nameLength = strlen(name);
    size_t suffixLength = strlen(suffix);
    if (suffixLength > nameLength) {
        return 0;
    }
    const char *tail = name + (nameLength - suffixLength);
    for (size_t index = 0; index < suffixLength; index++) {
        if (kpl_ascii_lower(tail[index]) != kpl_ascii_lower(suffix[index])) {
            return 0;
        }
    }
    return 1;
}

/// Italic and bold from the font's descriptor flags, weight and name. Names follow common foundry conventions:
/// "Georgia-Italic", "ABCDEF+LiberationSerif-BoldItalic", "Times-Oblique", "MinionPro-It" / "-BoldIt",
/// "Garamond,Italic", or abbreviated "-Ital" / "BoldItal" (a bare "...ital" ending is not enough: "Digital").
static void kpl_classify_font(const char *name, int pdfFlags, int weight, int *italic, int *bold) {
    int isItalic = (pdfFlags & (1 << 6)) != 0;          // descriptor flag 7: Italic
    int isBold = (pdfFlags & (1 << 18)) != 0 || weight >= 600;  // flag 19: ForceBold
    if (name != NULL && name[0] != '\0') {
        if (!isItalic) {
            isItalic = kpl_name_contains(name, "italic")
                || kpl_name_contains(name, "oblique")
                || kpl_name_contains(name, "-ital")
                || kpl_name_contains(name, ",ital")
                || kpl_name_ends_with(name, "boldital")
                || kpl_name_ends_with(name, "reguital")
                || kpl_name_ends_with(name, "lighital")
                || kpl_name_ends_with(name, "mediital")
                || kpl_name_ends_with(name, "-it")
                || kpl_name_ends_with(name, ",it")
                || kpl_name_ends_with(name, "boldit");
        }
        if (!isBold) {
            isBold = kpl_name_contains(name, "bold")
                || kpl_name_contains(name, "black")
                || kpl_name_contains(name, "heavy");
        }
    }
    *italic = isItalic;
    *bold = isBold;
}

// MARK: - Library lock

static pthread_mutex_t kplLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_once_t kplInitOnce = PTHREAD_ONCE_INIT;

static void kpl_init_library(void) {
    FPDF_LIBRARY_CONFIG config;
    memset(&config, 0, sizeof(config));
    config.version = 2;
    FPDF_InitLibraryWithConfig(&config);
}

static void kpl_lock(void) {
    pthread_once(&kplInitOnce, kpl_init_library);
    pthread_mutex_lock(&kplLock);
}

static void kpl_unlock(void) {
    pthread_mutex_unlock(&kplLock);
}

// MARK: - Document

struct KPLDocument {
    FPDF_DOCUMENT pdf;
    size_t pageCount;
    float linePitch;   // < 0 until estimated
};

static KPLError kpl_map_pdfium_error(unsigned long code) {
    switch (code) {
        case FPDF_ERR_FILE: return KPL_ERR_FILE;
        case FPDF_ERR_FORMAT: return KPL_ERR_FORMAT;
        case FPDF_ERR_PASSWORD: return KPL_ERR_PASSWORD;
        case FPDF_ERR_SECURITY: return KPL_ERR_SECURITY;
        case FPDF_ERR_PAGE: return KPL_ERR_PAGE;
        default: return KPL_ERR_UNKNOWN;
    }
}

KPLDocument *kpl_document_open(const char *path, KPLError *error) {
    if (error != NULL) {
        *error = KPL_OK;
    }
    if (path == NULL) {
        if (error != NULL) {
            *error = KPL_ERR_ARGUMENT;
        }
        return NULL;
    }
    KPLDocument *document = kpl_calloc(1, sizeof(KPLDocument));
    if (document == NULL) {
        if (error != NULL) {
            *error = KPL_ERR_MEMORY;
        }
        return NULL;
    }
    kpl_lock();
    document->pdf = FPDF_LoadDocument(path, NULL);
    KPLError openError = KPL_OK;
    if (document->pdf == NULL) {
        openError = kpl_map_pdfium_error(FPDF_GetLastError());
    } else {
        int count = FPDF_GetPageCount(document->pdf);
        document->pageCount = count > 0 ? (size_t)count : 0;
    }
    kpl_unlock();
    if (openError != KPL_OK) {
        free(document);
        if (error != NULL) {
            *error = openError;
        }
        return NULL;
    }
    document->linePitch = -1.0f;
    return document;
}

size_t kpl_document_page_count(const KPLDocument *document) {
    return document != NULL ? document->pageCount : 0;
}

void kpl_document_close(KPLDocument *document) {
    if (document == NULL) {
        return;
    }
    kpl_lock();
    if (document->pdf != NULL) {
        FPDF_CloseDocument(document->pdf);
    }
    kpl_unlock();
    free(document);
}

void kpl_page_free(KPLPage *page) {
    if (page == NULL) {
        return;
    }
    for (size_t index = 0; index < page->fontCount; index++) {
        free(page->fonts[index].name);
    }
    free(page->fonts);
    free(page->chars);
    free(page->lines);
    free(page->blocks);
    free(page->vectors);
    free(page);
}

// MARK: - Page geometry

/// Affine map from PDF user space to the top-left, y-down page space (after crop box and /Rotate).
typedef struct {
    double a, b, c, d, e, f;  // x' = a*x + c*y + e ; y' = b*x + d*y + f
} KPLAffine;

static void kpl_apply(const KPLAffine *m, double x, double y, float *outX, float *outY) {
    *outX = (float)(m->a * x + m->c * y + m->e);
    *outY = (float)(m->b * x + m->d * y + m->f);
}

static KPLAffine kpl_multiply(const KPLAffine *first, const KPLAffine *then) {
    // Applies `first`, then `then`.
    KPLAffine r;
    r.a = first->a * then->a + first->b * then->c;
    r.b = first->a * then->b + first->b * then->d;
    r.c = first->c * then->a + first->d * then->c;
    r.d = first->c * then->b + first->d * then->d;
    r.e = first->e * then->a + first->f * then->c + then->e;
    r.f = first->e * then->b + first->f * then->d + then->f;
    return r;
}

/// FPDF_PageToDevice answers in whole device units, so map at 64 units per point and far-apart points, then
/// divide: the derived matrix is accurate to well under a hundredth of a point. A page too large for 64 units per
/// point in an int (a media box of millions of points) gets fewer units per point, so device sizes stay well inside
/// int range, and the far points move further apart, so the matrix keeps its precision. The points mapped are the
/// page box's own corner and points a span away from it, never user-space (0, 0): a box may start tens of millions
/// of points from the origin, where the origin's device position would not fit in an int.
static KPLAffine kpl_page_affine(FPDF_PAGE page, float width, float height) {
    const double maxDevice = 4.0e8;  // device sizes, offsets and spans together stay below INT_MAX
    double largest = width > height ? (double)width : (double)height;
    double scale = 64.0;
    if (largest * scale > maxDevice) {
        scale = maxDevice / largest;
    }
    int sizeX = (int)lround(fmin((double)width * scale, maxDevice));
    int sizeY = (int)lround(fmin((double)height * scale, maxDevice));
    if (sizeX < 1) {
        sizeX = 1;
    }
    if (sizeY < 1) {
        sizeY = 1;
    }
    // The corner of the page's box (media box clipped by crop box) in user space.
    double cornerX = 0.0, cornerY = 0.0;
    FS_RECTF bounds;
    if (FPDF_GetPageBoundingBox(page, &bounds) && kpl_finite(bounds.left) && kpl_finite(bounds.right)
        && kpl_finite(bounds.top) && kpl_finite(bounds.bottom)) {
        cornerX = fmin((double)bounds.left, (double)bounds.right);
        cornerY = fmin((double)bounds.top, (double)bounds.bottom);
    }
    int x0 = 0, y0 = 0, x1 = 0, y1 = 0, x2 = 0, y2 = 0;
    const double span = largest > 4096.0 ? largest : 4096.0;
    FPDF_PageToDevice(page, 0, 0, sizeX, sizeY, 0, cornerX, cornerY, &x0, &y0);
    FPDF_PageToDevice(page, 0, 0, sizeX, sizeY, 0, cornerX + span, cornerY, &x1, &y1);
    FPDF_PageToDevice(page, 0, 0, sizeX, sizeY, 0, cornerX, cornerY + span, &x2, &y2);
    KPLAffine m;
    m.a = (x1 - x0) / scale / span;
    m.b = (y1 - y0) / scale / span;
    m.c = (x2 - x0) / scale / span;
    m.d = (y2 - y0) / scale / span;
    // The page maps to the device turned by a multiple of a quarter turn at one point per point, so each entry is
    // 0 or +-1 up to the device rounding. Snap it: far from user-space (0, 0) the rounding, times the corner's
    // distance from the origin, would shift the whole page.
    double *entries[4] = { &m.a, &m.b, &m.c, &m.d };
    for (int index = 0; index < 4; index++) {
        double nearest = round(*entries[index]);
        if (fabs(*entries[index] - nearest) < 1e-3) {
            *entries[index] = nearest;
        }
    }
    // x' = a*(x - cornerX) + c*(y - cornerY) + x0/scale, written as one affine map of (x, y).
    m.e = x0 / scale - (m.a * cornerX + m.c * cornerY);
    m.f = y0 / scale - (m.b * cornerX + m.d * cornerY);
    return m;
}

/// Applies only the linear part of `m` to the vector (x, y).
static void kpl_direction(const KPLAffine *m, double x, double y, double *outX, double *outY) {
    *outX = m->a * x + m->c * y;
    *outY = m->b * x + m->d * y;
}

static KPLRect kpl_transform_rect(const KPLAffine *m, double left, double bottom, double right, double top) {
    float xs[4], ys[4];
    kpl_apply(m, left, bottom, &xs[0], &ys[0]);
    kpl_apply(m, right, bottom, &xs[1], &ys[1]);
    kpl_apply(m, right, top, &xs[2], &ys[2]);
    kpl_apply(m, left, top, &xs[3], &ys[3]);
    KPLRect r = { xs[0], ys[0], xs[0], ys[0] };
    for (int index = 1; index < 4; index++) {
        r.x0 = kpl_minf(r.x0, xs[index]);
        r.y0 = kpl_minf(r.y0, ys[index]);
        r.x1 = kpl_maxf(r.x1, xs[index]);
        r.y1 = kpl_maxf(r.y1, ys[index]);
    }
    return r;
}

// MARK: - Page filling

KPLError kpl_page_append_char(KPLPage *page, const KPLChar *ch) {
    // Hand-filled pages have no capacity field: capacity is the smallest power of two >= 64 that holds charCount,
    // so grow exactly when charCount reaches it.
    size_t count = page->charCount;
    if (count == 0 || (count >= 64 && (count & (count - 1)) == 0)) {
        size_t newCapacity = count < 64 ? 64 : count * 2;
        KPLChar *grown = kpl_realloc(page->chars, newCapacity * sizeof(KPLChar));
        if (grown == NULL) {
            return KPL_ERR_MEMORY;
        }
        page->chars = grown;
    }
    page->chars[page->charCount++] = *ch;
    return KPL_OK;
}

/// The index of the page's font with this name, flags and weight, added when it is new. Returns -1 when memory runs
/// out (and only then).
static int kpl_find_or_add_font(KPLPage *page, size_t *fontCapacity, const char *name, int pdfFlags, int weight) {
    for (size_t index = 0; index < page->fontCount; index++) {
        KPLFont *font = &page->fonts[index];
        if (font->pdfFlags == pdfFlags && font->weight == weight && strcmp(font->name, name) == 0) {
            return (int)index;
        }
    }
    if (!kpl_reserve((void **)&page->fonts, fontCapacity, page->fontCount + 1, sizeof(KPLFont))) {
        return -1;
    }
    size_t length = strlen(name);
    char *copy = kpl_malloc(length + 1);
    if (copy == NULL) {
        return -1;
    }
    memcpy(copy, name, length + 1);
    KPLFont *font = &page->fonts[page->fontCount];
    font->name = copy;
    font->pdfFlags = pdfFlags;
    font->weight = weight;
    kpl_classify_font(copy, pdfFlags, weight, &font->italic, &font->bold);
    return (int)page->fontCount++;
}

/// The character a C1 control code (U+0080 to U+009F) stands for in a PDF whose font maps its codes the Windows
/// way, as some writers do: U+0093 is a left double quote, U+0097 an em dash. Codes Windows leaves unused map to 0.
static uint32_t kpl_c1_as_windows(uint32_t code) {
    static const uint16_t windows[32] = {
        0x20AC, 0, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021, 0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0,
        0x017D, 0, 0, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014, 0x02DC, 0x2122, 0x0161, 0x203A,
        0x0153, 0, 0x017E, 0x0178};
    return code >= 0x80 && code <= 0x9F ? windows[code - 0x80] : code;
}

/// A kashida: the stroke a justified Arabic line draws inside a word to stretch it. It is no text, but PDFs map
/// its glyph to whatever the font's text map says: PDFium has reported LibreOffice's as U+0002, U+0003, U+0004,
/// "$", "#" and ".". Its ink is a thin stroke lying on the baseline (its bottom from 0.05 em below it to 0.08 em
/// above), at most 0.15 em tall, 0.05 to 4 em wide and at least twice as wide as tall, its baseline within 0.3 em
/// of the letter before, between two right-to-left letters (up to four strokes in a row). A hyphen or dash stands
/// higher (a serif face's hyphen sits 0.2 em up, so Hebrew "-" between letters is kept), an underscore lower, and a
/// full stop is about as tall as it is wide. A leader or an ellipsis (U+2024 to U+2026, the C1 code U+0085 that a
/// Windows-1252 text map uses for one (kpl_c1_as_windows), or one glyph that PDFium
/// reads as "...", each dot at the glyph's origin) is dots on the baseline whose ink box looks just like a stroke's,
/// so those are never taken for one. A stroke glyph that PDFium reads as two characters at one origin ("~~") is
/// still a stroke: only full stops sharing an origin make an ellipsis.
static int kpl_is_kashida_stroke(const KPLPage *page, FPDF_TEXTPAGE text, const KPLAffine *toPage, int index,
                                 int count) {
    if (page->charCount == 0 || index + 1 >= count || FPDFText_IsGenerated(text, index) == 1) {
        return 0;
    }
    // A long stretch can be drawn as a few strokes in a row: look past the others to the letter they lead to.
    unsigned int stroke = FPDFText_GetUnicode(text, index);
    double strokeX = 0, strokeY = 0, nextX = 0, nextY = 0;
    uint32_t meant = kpl_c1_as_windows(stroke);
    if ((meant >= 0x2024 && meant <= 0x2026)
        || (stroke == '.' && FPDFText_GetUnicode(text, index + 1) == stroke
            && FPDFText_GetCharOrigin(text, index, &strokeX, &strokeY)
            && FPDFText_GetCharOrigin(text, index + 1, &nextX, &nextY) && fabs(strokeX - nextX) <= 0.01
            && fabs(strokeY - nextY) <= 0.01)) {
        return 0;  // an ellipsis, or one glyph standing for a few characters ("..." for an ellipsis glyph)
    }
    int after = index + 1;
    while (after + 1 < count && after - index < 4 && FPDFText_IsGenerated(text, after) != 1
           && FPDFText_GetUnicode(text, after) == stroke) {
        after++;
    }
    const KPLChar *before = &page->chars[page->charCount - 1];
    if ((before->flags & KPL_CHAR_GENERATED) != 0 || !kpl_is_strong_rtl(before->code)
        || FPDFText_IsGenerated(text, after) == 1 || !kpl_is_strong_rtl(FPDFText_GetUnicode(text, after))) {
        return 0;
    }
    double left = 0, right = 0, bottom = 0, top = 0, originX = 0, originY = 0;
    if (!FPDFText_GetCharBox(text, index, &left, &right, &bottom, &top)
        || !FPDFText_GetCharOrigin(text, index, &originX, &originY)) {
        return 0;
    }
    KPLRect ink = kpl_transform_rect(toPage, left, bottom, right, top);
    float baselineX = 0, baseline = 0;
    kpl_apply(toPage, originX, originY, &baselineX, &baseline);
    float size = before->size;
    float height = ink.y1 - ink.y0;
    float width = ink.x1 - ink.x0;
    // Page space runs downward: the ink's bottom edge is y1.
    return size > 0.0f && kpl_finite(height) && kpl_finite(width) && kpl_finite(baseline) && height <= 0.15f * size
        && width > 0.05f * size && width >= 2.0f * height && width < 4.0f * size && ink.y1 <= baseline + 0.05f * size
        && ink.y1 >= baseline - 0.08f * size && fabsf(baseline - before->baseline) <= 0.3f * size;
}

/// Gives the right-to-left letter read just before a kashida stretch (see kpl_is_kashida_stroke) the stretch's
/// width: the stretch joins it to the next letter, and left out it would read as a word space.
static void kpl_absorb_kashida(KPLPage *page, FPDF_TEXTPAGE text, const KPLAffine *toPage, int index) {
    FS_RECTF stretch;
    if (page->charCount == 0 || FPDFText_IsGenerated(text, index) == 1
        || !FPDFText_GetLooseCharBox(text, index, &stretch)) {
        return;
    }
    KPLChar *letter = &page->chars[page->charCount - 1];
    KPLRect box = kpl_transform_rect(toPage, stretch.left, stretch.bottom, stretch.right, stretch.top);
    if ((letter->flags & KPL_CHAR_GENERATED) == 0 && kpl_is_strong_rtl(letter->code) && kpl_finite(box.x0)
        && kpl_finite(box.x1) && box.x1 - box.x0 < 4.0f * letter->size && box.y0 < letter->baseline
        && box.y1 > letter->baseline - 0.5f * letter->size) {
        letter->box.x0 = kpl_minf(letter->box.x0, box.x0);
        letter->box.x1 = kpl_maxf(letter->box.x1, box.x1);
        if (letter->advanceX1 > letter->advanceX0) {
            letter->advanceX0 = kpl_minf(letter->advanceX0, box.x0);
            letter->advanceX1 = kpl_maxf(letter->advanceX1, box.x1);
        }
    }
}

/// Whether two characters read in a row come from one glyph: the same box and baseline, neither generated nor
/// whitespace. A glyph whose text is several characters (an Arabic lam-alef, a ligature) gives each of them its box.
static int kpl_same_glyph(const KPLChar *a, const KPLChar *b) {
    if (((a->flags | b->flags) & KPL_CHAR_GENERATED) != 0 || kpl_is_whitespace(a->code) || kpl_is_whitespace(b->code)) {
        return 0;
    }
    return fabsf(a->box.x0 - b->box.x0) <= 0.01f && fabsf(a->box.x1 - b->box.x1) <= 0.01f
        && fabsf(a->box.y0 - b->box.y0) <= 0.01f && fabsf(a->box.y1 - b->box.y1) <= 0.01f
        && fabsf(a->baseline - b->baseline) <= 0.01f && a->size == b->size;
}

/// PDFium reverses a right-to-left run unit by unit, so the characters of one glyph that stands for several (an
/// Arabic lam-alef, read as alef then lam) come out backwards. Puts each such glyph's characters back in their
/// logical order, when one of them is a right-to-left letter.
static void kpl_unreverse_ligatures(KPLPage *page) {
    size_t at = 0;
    while (at < page->charCount) {
        size_t end = at + 1;
        int rtl = kpl_is_strong_rtl(page->chars[at].code);
        while (end < page->charCount && kpl_same_glyph(&page->chars[at], &page->chars[end])) {
            rtl = rtl || kpl_is_strong_rtl(page->chars[end].code);
            end++;
        }
        if (end - at >= 2 && rtl) {
            for (size_t low = at, high = end - 1; low < high; low++, high--) {
                KPLChar swap = page->chars[low];
                page->chars[low] = page->chars[high];
                page->chars[high] = swap;
            }
        }
        at = end;
    }
}

/// A drawn space whose middle stands outside the characters read either side of it, while those two touch, breaks
/// no word there: LibreOffice writes a kashida-stretched Arabic word in pieces, and PDFium can read the
/// word's closing space between them. Such a space is dropped (the word's real end still shows as a gap).
static void kpl_drop_stray_spaces(KPLPage *page) {
    size_t kept = 0;
    for (size_t index = 0; index < page->charCount; index++) {
        const KPLChar *space = &page->chars[index];
        if (index > 0 && index + 1 < page->charCount && (space->flags & KPL_CHAR_GENERATED) == 0
            && kpl_is_whitespace(space->code)) {
            const KPLChar *before = &page->chars[kept - 1];
            const KPLChar *after = &page->chars[index + 1];
            float size = before->size;
            float left = kpl_minf(before->box.x0, after->box.x0);
            float right = kpl_maxf(before->box.x1, after->box.x1);
            float apart = kpl_maxf(before->box.x0, after->box.x0) - kpl_minf(before->box.x1, after->box.x1);
            if (((before->flags | after->flags) & KPL_CHAR_GENERATED) == 0 && !kpl_is_whitespace(before->code)
                && !kpl_is_whitespace(after->code) && size > 0.0f
                && fabsf(before->baseline - after->baseline) <= 0.3f * size
                && fabsf(space->baseline - before->baseline) <= 0.3f * size && apart <= 0.1f * size
                && fabsf(0.5f * (space->box.x0 + space->box.x1) - 0.5f * (left + right))
                       > 0.5f * (right - left) + 0.02f * size) {
                continue;
            }
        }
        page->chars[kept++] = page->chars[index];
    }
    page->charCount = kept;
}

/// For a character drawn at a negative font size: +1 when the origins of its text object's glyphs step along its
/// matrix's x axis (a font matrix that mirrors the glyphs cancels the half turn), -1 when they step against it. With
/// no neighbour in the same object to tell by, the glyph's advance box says: +1 when its middle lies ahead.
static double kpl_origin_step_sign(FPDF_TEXTPAGE text, int index, int count, FPDF_PAGEOBJECT object,
                                   FS_MATRIX matrix) {
    double x = 0, y = 0, otherX = 0, otherY = 0;
    if (object == NULL || !FPDFText_GetCharOrigin(text, index, &x, &y)) {
        return -1.0;
    }
    for (int step = 1; step >= -1; step -= 2) {
        int other = index + step;
        if (other < 0 || other >= count || FPDFText_IsGenerated(text, other) == 1
            || FPDFText_GetTextObject(text, other) != object || !FPDFText_GetCharOrigin(text, other, &otherX, &otherY)) {
            continue;
        }
        double along = ((otherX - x) * matrix.a + (otherY - y) * matrix.b) * step;
        if (along != 0) {
            return along > 0 ? 1.0 : -1.0;
        }
    }
    // No neighbour: a glyph's advance box lies ahead of its origin as drawn, so its middle tells the way.
    FS_RECTF box;
    if (FPDFText_GetLooseCharBox(text, index, &box)) {
        double along = (0.5 * ((double)box.left + box.right) - x) * matrix.a
            + (0.5 * ((double)box.bottom + box.top) - y) * matrix.b;
        if (along > 0) {
            return 1.0;
        }
    }
    return -1.0;
}


/// Reads every character with its geometry and style. Coordinates are converted to page space.
static KPLError kpl_read_chars(KPLPage *page, FPDF_TEXTPAGE text, const KPLAffine *toPage) {
    int count = FPDFText_CountChars(text);
    if (count <= 0) {
        return KPL_OK;
    }
    size_t charCapacity = 0;
    size_t fontCapacity = 0;
    if (!kpl_reserve((void **)&page->chars, &charCapacity, (size_t)count, sizeof(KPLChar))) {
        return KPL_ERR_MEMORY;
    }

    FPDF_PAGEOBJECT lastObject = NULL;
    int objectFont = -1;
    int objectDrawnBold = 0;
    float lastSize = 10.0f;
    float lastBaseline = 0.0f;
    float lastRight = 0.0f;
    char nameBuffer[256];

    // `step` is how many of PDFium's indices the character read at `index` takes: 2 for a joined surrogate pair (see
    // below), else 1. Every path through the loop, `continue` included, moves on by it.
    int step = 1;
    for (int index = 0; index < count; index += step) {
        step = 1;
        KPLChar ch;
        memset(&ch, 0, sizeof(ch));
        ch.font = -1;
        unsigned int unicode = FPDFText_GetUnicode(text, index);
        // A character above U+FFFF (an emoji, a mathematical letter) comes from PDFium as two indices holding its
        // UTF-16 surrogate halves at the same origin: high then low, or low then high inside a right-to-left run
        // (PDFium reverses such runs unit by unit). Join them into one character with the first index's geometry,
        // and step over the second index. A lone half stays U+FFFD.
        if (unicode >= 0xD800 && unicode <= 0xDBFF && index + 1 < count
            && FPDFText_IsGenerated(text, index + 1) != 1) {
            unsigned int low = FPDFText_GetUnicode(text, index + 1);
            if (low >= 0xDC00 && low <= 0xDFFF) {
                unicode = 0x10000u + ((unicode - 0xD800u) << 10) + (low - 0xDC00u);
                step = 2;
            }
        } else if (unicode >= 0xDC00 && unicode <= 0xDFFF && index + 1 < count
                   && FPDFText_IsGenerated(text, index + 1) != 1) {
            unsigned int high = FPDFText_GetUnicode(text, index + 1);
            double lowX = 0, lowY = 0, highX = 0, highY = 0;
            if (high >= 0xD800 && high <= 0xDBFF && FPDFText_GetCharOrigin(text, index, &lowX, &lowY)
                && FPDFText_GetCharOrigin(text, index + 1, &highX, &highY)
                && fabs(lowX - highX) <= 0.01 && fabs(lowY - highY) <= 0.01) {
                unicode = 0x10000u + ((high - 0xD800u) << 10) + (unicode - 0xDC00u);
                step = 2;
            }
        }
        if (unicode < 0x20 && FPDFText_IsHyphen(text, index) == 1) {
            // PDFium reports a hyphen that ends a line as U+0002, and says it is a hyphen. The PDF drew a plain
            // hyphen there, and the paragraph rules need to see it to keep a hyphenated word from being treated as a
            // verse break. (A U+0002 that is no hyphen, such as a kashida stretch, is dropped below.)
            unicode = '-';
        }
        if (unicode > 0x20 && !kpl_is_whitespace(unicode) && !kpl_is_strong_rtl(unicode)
            && kpl_is_kashida_stroke(page, text, toPage, index, count)) {
            kpl_absorb_kashida(page, text, toPage, index);
            continue;
        }
        if (unicode == 0 || unicode > 0x10FFFF || (unicode >= 0xD800 && unicode <= 0xDFFF)) {
            unicode = 0xFFFD;
        }
        unicode = kpl_c1_as_windows(unicode);
        if ((unicode < 0x20 && unicode != '\t' && unicode != '\n' && unicode != '\r') || unicode == 0x7F) {
            // Any other control character carries no text (a C1 code Windows leaves unused maps to 0). One
            // that stretches a justified Arabic word (a kashida; see kpl_absorb_kashida) still joins the
            // letters on either side.
            kpl_absorb_kashida(page, text, toPage, index);
            continue;
        }
        ch.code = unicode;
        int generated = FPDFText_IsGenerated(text, index) == 1;
        if (!generated && kpl_is_whitespace(unicode) && FPDFText_GetTextObject(text, index) == NULL) {
            // A space PDFium made up without marking it generated (it does so at the far side of a gap in
            // right-to-left text): no text object drew it, so it is a hint like any generated space.
            generated = 1;
        }

        if (generated) {
            // PDFium's inserted spaces and line breaks carry no geometry of their own; place them at the end of the
            // previous real character. kpl_build_layout treats them as hints only.
            ch.flags = KPL_CHAR_GENERATED;
            ch.size = lastSize;
            ch.baseline = lastBaseline;
            ch.box.x0 = lastRight;
            ch.box.x1 = lastRight;
            ch.box.y0 = lastBaseline - 0.88f * lastSize;
            ch.box.y1 = lastBaseline + 0.25f * lastSize;
            page->chars[page->charCount++] = ch;
            continue;
        }

        FPDF_PAGEOBJECT object = FPDFText_GetTextObject(text, index);
        if (object != lastObject) {
            lastObject = object;
            objectFont = -1;
            objectDrawnBold = 0;
            int pdfFlags = 0;
            unsigned long length = FPDFText_GetFontInfo(text, index, nameBuffer, sizeof(nameBuffer), &pdfFlags);
            if (length == 0 || length > sizeof(nameBuffer)) {
                nameBuffer[0] = '\0';
                if (length > sizeof(nameBuffer)) {
                    // Name too long for the buffer: flags were not filled in; read them with a bigger buffer.
                    char *big = kpl_malloc(length);
                    if (big == NULL) {
                        return KPL_ERR_MEMORY;  // the page fails rather than lose its font's style
                    }
                    FPDFText_GetFontInfo(text, index, big, length, &pdfFlags);
                    size_t copyLength = sizeof(nameBuffer) - 1;
                    memcpy(nameBuffer, big, copyLength);
                    nameBuffer[copyLength] = '\0';
                    free(big);
                }
            }
            int weight = FPDFText_GetFontWeight(text, index);
            objectFont = kpl_find_or_add_font(page, &fontCapacity, nameBuffer, pdfFlags, weight);
            if (objectFont < 0) {
                return KPL_ERR_MEMORY;
            }
            if (object != NULL) {
                int mode = FPDFTextObj_GetTextRenderMode(object);
                objectDrawnBold = (mode == FPDF_TEXTRENDERMODE_FILL_STROKE
                                   || mode == FPDF_TEXTRENDERMODE_FILL_STROKE_CLIP);
            }
        }
        ch.font = objectFont;
        if (objectFont >= 0) {
            if (page->fonts[objectFont].italic) {
                ch.flags |= KPL_CHAR_ITALIC;
            }
            if (page->fonts[objectFont].bold) {
                ch.flags |= KPL_CHAR_BOLD;
            }
        }
        if (objectDrawnBold) {
            ch.flags |= KPL_CHAR_DRAWN_BOLD;
        }

        // Effective size: the font size scaled by the character's matrix (text matrix and CTM).
        double fontSize = FPDFText_GetFontSize(text, index);
        FS_MATRIX matrix = { 1, 0, 0, 1, 0, 0 };
        int haveMatrix = FPDFText_GetMatrix(text, index, &matrix) ? 1 : 0;
        double scale = 1.0;
        if (haveMatrix) {
            double determinant = fabs((double)matrix.a * matrix.d - (double)matrix.b * matrix.c);
            if (determinant > 0) {
                scale = sqrt(determinant);
            }
            // A forward slant made by the matrix rather than the font (synthetic italic).
            if (fabs(matrix.b) < 0.05 * fabs(matrix.a) && fabs(matrix.d) > 0 && matrix.c / matrix.d > 0.12) {
                ch.flags |= KPL_CHAR_ITALIC;
            }
            // The direction the text runs, in page (reading-frame) space. More than about 10 degrees off
            // left-to-right horizontal is sideways or diagonal text: kept out of lines (see kpl_build_lines).
            // A negative font size turns the glyphs half a turn on top of the matrix (PDF 9.4.4), unless the font's
            // own matrix (a Type 3 font's FontMatrix) mirrors them back: the way the text object's glyph origins
            // step says which.
            double sign = fontSize < 0 ? kpl_origin_step_sign(text, index, count, object, matrix) : 1.0;
            double dx = 0, dy = 0;
            kpl_direction(toPage, sign * matrix.a, sign * matrix.b, &dx, &dy);
            if (!(dx > 0) || fabs(dy) > 0.18 * dx) {
                ch.flags |= KPL_CHAR_ROTATED;
            }
        }
        float size = (float)(fabs(fontSize) * scale);

        FS_RECTF loose = { 0, 0, 0, 0 };
        int haveLoose = FPDFText_GetLooseCharBox(text, index, &loose) ? 1 : 0;
        KPLRect looseBox = { 0, 0, 0, 0 };
        if (haveLoose) {
            looseBox = kpl_transform_rect(toPage, loose.left, loose.bottom, loose.right, loose.top);
        }
        if (!(size > 0.5f) || !kpl_finite(size) || size > 2000.0f) {
            float looseHeight = looseBox.y1 - looseBox.y0;
            size = looseHeight > 0.5f ? looseHeight / 1.13f : lastSize;
        }
        ch.size = size;

        double originX = 0, originY = 0;
        float baselineX = 0, baselineY = 0;
        if (FPDFText_GetCharOrigin(text, index, &originX, &originY)) {
            kpl_apply(toPage, originX, originY, &baselineX, &baselineY);
        } else {
            baselineX = lastRight;
            baselineY = haveLoose ? looseBox.y1 - 0.25f * size : lastBaseline;
        }
        ch.baseline = baselineY;

        double left = 0, right = 0, bottom = 0, top = 0;
        int haveTight = FPDFText_GetCharBox(text, index, &left, &right, &bottom, &top) ? 1 : 0;
        KPLRect tightBox = { 0, 0, 0, 0 };
        float tightWidth = 0;
        if (haveTight) {
            // Width as PDFium reports it: right < left is a defect we must not let through even if the rectangle
            // transform below would silently normalize it.
            tightWidth = (float)(right - left);
            tightBox = kpl_transform_rect(toPage, left, bottom, right, top);
        }
        float looseWidth = looseBox.x1 - looseBox.x0;
        float looseHeight = looseBox.y1 - looseBox.y0;

        // Horizontal extent: the glyph's own box when it is sane, else the loose box, else built from the origin.
        if (haveTight && tightWidth > 0.01f && (tightBox.x1 - tightBox.x0) < 4.0f * size
            && kpl_finite(tightBox.x0) && kpl_finite(tightBox.x1)) {
            ch.box.x0 = tightBox.x0;
            ch.box.x1 = tightBox.x1;
        } else if (haveLoose && looseWidth > 0.01f && looseWidth < 4.0f * size) {
            ch.box.x0 = looseBox.x0;
            ch.box.x1 = looseBox.x1;
            ch.flags |= KPL_CHAR_BOX_REPAIRED;
        } else {
            ch.box.x0 = baselineX;
            ch.box.x1 = baselineX + 0.5f * size;
            ch.flags |= KPL_CHAR_BOX_REPAIRED;
        }
        // Vertical extent: the font's (loose) box, so ink height never matters.
        if (haveLoose && looseHeight > 0.3f * size && looseHeight < 3.0f * size) {
            ch.box.y0 = looseBox.y0;
            ch.box.y1 = looseBox.y1;
        } else {
            ch.box.y0 = baselineY - 0.88f * size;
            ch.box.y1 = baselineY + 0.25f * size;
        }

        // Advance extent (the loose box), for measuring the gaps between letters: ink boxes make narrow or
        // round glyphs look far apart (CJK, "i", "l"). Only a sane one is kept; else `box` stands in.
        if (haveLoose && looseWidth > 0.01f && looseWidth < 4.0f * size && kpl_finite(looseBox.x0)
            && kpl_finite(looseBox.x1)) {
            ch.advanceX0 = looseBox.x0;
            ch.advanceX1 = looseBox.x1;
        }

        lastSize = size;
        lastBaseline = ch.baseline;
        lastRight = ch.box.x1;
        page->chars[page->charCount++] = ch;
    }
    kpl_unreverse_ligatures(page);
    kpl_drop_stray_spaces(page);
    return KPL_OK;
}

typedef struct {
    KPLVector *items;
    size_t count;
    size_t capacity;
} KPLVectorList;

static int kpl_is_axis_aligned_rectangle(const float *xs, const float *ys, int pointCount) {
    // Four corners, optionally a fifth repeating the first, each edge horizontal or vertical, two distinct x and
    // two distinct y values.
    const float tolerance = 0.5f;
    if (pointCount == 5) {
        if (fabsf(xs[4] - xs[0]) > tolerance || fabsf(ys[4] - ys[0]) > tolerance) {
            return 0;
        }
        pointCount = 4;
    }
    if (pointCount != 4) {
        return 0;
    }
    for (int index = 0; index < 4; index++) {
        int next = (index + 1) % 4;
        int horizontal = fabsf(ys[index] - ys[next]) <= tolerance;
        int vertical = fabsf(xs[index] - xs[next]) <= tolerance;
        if (!horizontal && !vertical) {
            return 0;
        }
    }
    float minX = xs[0], maxX = xs[0], minY = ys[0], maxY = ys[0];
    for (int index = 1; index < 4; index++) {
        minX = kpl_minf(minX, xs[index]);
        maxX = kpl_maxf(maxX, xs[index]);
        minY = kpl_minf(minY, ys[index]);
        maxY = kpl_maxf(maxY, ys[index]);
    }
    for (int index = 0; index < 4; index++) {
        int onX = fabsf(xs[index] - minX) <= tolerance || fabsf(xs[index] - maxX) <= tolerance;
        int onY = fabsf(ys[index] - minY) <= tolerance || fabsf(ys[index] - maxY) <= tolerance;
        if (!onX || !onY) {
            return 0;
        }
    }
    return 1;
}

static int kpl_path_is_rectangle(FPDF_PAGEOBJECT path, const KPLAffine *toPage, int stroked) {
    int segments = FPDFPath_CountSegments(path);
    if (segments < 2 || segments > 5) {
        return 0;
    }
    float xs[5], ys[5];
    for (int index = 0; index < segments; index++) {
        FPDF_PATHSEGMENT segment = FPDFPath_GetPathSegment(path, index);
        if (segment == NULL) {
            return 0;
        }
        int type = FPDFPathSegment_GetType(segment);
        if (index == 0 ? type != FPDF_SEGMENT_MOVETO : type != FPDF_SEGMENT_LINETO) {
            return 0;
        }
        float x = 0, y = 0;
        if (!FPDFPathSegment_GetPoint(segment, &x, &y)) {
            return 0;
        }
        kpl_apply(toPage, x, y, &xs[index], &ys[index]);
    }
    if (segments == 2) {
        // One straight stroke: a drawn rule or a table border. It covers a thin rectangle on the page.
        return stroked && (fabsf(xs[0] - xs[1]) <= 0.5f || fabsf(ys[0] - ys[1]) <= 0.5f);
    }
    return kpl_is_axis_aligned_rectangle(xs, ys, segments);
}

/// Walks page objects (recursing into form XObjects with their matrices) and records visible paths.
/// `toPage` maps the current object space (form space inside forms) to page space.
static int kpl_collect_vectors(FPDF_PAGEOBJECT object, const KPLAffine *parentToPage, KPLVectorList *list, int depth) {
    int type = FPDFPageObj_GetType(object);
    if (type == FPDF_PAGEOBJ_FORM) {
        if (depth >= 16) {
            return 1;
        }
        FS_MATRIX matrix;
        KPLAffine formToPage = *parentToPage;
        if (FPDFPageObj_GetMatrix(object, &matrix)) {
            KPLAffine formToParent = { matrix.a, matrix.b, matrix.c, matrix.d, matrix.e, matrix.f };
            formToPage = kpl_multiply(&formToParent, parentToPage);
        }
        int count = FPDFFormObj_CountObjects(object);
        for (int index = 0; index < count; index++) {
            FPDF_PAGEOBJECT child = FPDFFormObj_GetObject(object, (unsigned long)index);
            if (child != NULL && !kpl_collect_vectors(child, &formToPage, list, depth + 1)) {
                return 0;
            }
        }
        return 1;
    }
    if (type != FPDF_PAGEOBJ_PATH) {
        return 1;
    }
    int fillMode = FPDF_FILLMODE_NONE;
    FPDF_BOOL stroke = 0;
    if (!FPDFPath_GetDrawMode(object, &fillMode, &stroke)) {
        return 1;
    }
    if (fillMode == FPDF_FILLMODE_NONE && !stroke) {
        return 1;  // an invisible path draws nothing
    }
    float left = 0, bottom = 0, right = 0, top = 0;
    if (!FPDFPageObj_GetBounds(object, &left, &bottom, &right, &top)) {
        return 1;
    }
    KPLRect box = kpl_transform_rect(parentToPage, left, bottom, right, top);
    if (!kpl_finite(box.x0) || !kpl_finite(box.y0) || !kpl_finite(box.x1) || !kpl_finite(box.y1)) {
        return 1;
    }
    // Segment points are in the path's own space: path matrix first, then the parent's.
    KPLAffine pathToPage = *parentToPage;
    FS_MATRIX matrix;
    if (FPDFPageObj_GetMatrix(object, &matrix)) {
        KPLAffine pathToParent = { matrix.a, matrix.b, matrix.c, matrix.d, matrix.e, matrix.f };
        pathToPage = kpl_multiply(&pathToParent, parentToPage);
    }
    if (!kpl_reserve((void **)&list->items, &list->capacity, list->count + 1, sizeof(KPLVector))) {
        return 0;
    }
    KPLVector *vector = &list->items[list->count++];
    vector->box = box;
    vector->isRectangle = kpl_path_is_rectangle(object, &pathToPage, stroke ? 1 : 0);
    return 1;
}

/// Counts the page's non-space characters by the quarter turn (clockwise as seen on the page, 0-3) their text runs
/// at, into `votes`, and the lines each quarter turn's text makes into `lines` (a new line wherever the text of that
/// turn moves across its direction by more than 0.8 of its size, in stream order); characters at any other angle (a
/// diagonal watermark) count only in `*total`. `firstIndex[t]` is the first character index of each quarter turn
/// (INT_MAX when there is none).
static void kpl_quarter_turn_votes(FPDF_TEXTPAGE text, const KPLAffine *toPage, int votes[4], int lines[4],
                                   int firstIndex[4], int *total) {
    int count = FPDFText_CountChars(text);
    float lastCross[4] = { 0, 0, 0, 0 };
    for (int turns = 0; turns < 4; turns++) {
        votes[turns] = 0;
        lines[turns] = 0;
        firstIndex[turns] = INT_MAX;
    }
    *total = 0;
    for (int index = 0; index < count; index++) {
        if (FPDFText_IsGenerated(text, index) == 1 || kpl_is_whitespace(FPDFText_GetUnicode(text, index))) {
            continue;
        }
        (*total)++;
        FS_MATRIX matrix = { 1, 0, 0, 1, 0, 0 };
        int turns = 0;
        double scale = 1.0;
        if (FPDFText_GetMatrix(text, index, &matrix)) {
            double sign = FPDFText_GetFontSize(text, index) < 0  // as in kpl_read_chars
                ? kpl_origin_step_sign(text, index, count, FPDFText_GetTextObject(text, index), matrix) : 1.0;
            double dx = 0, dy = 0;
            kpl_direction(toPage, sign * matrix.a, sign * matrix.b, &dx, &dy);
            // Page space is y-down, so +y is a quarter turn clockwise from +x.
            if (dx > 0 && fabs(dy) <= 0.18 * dx) {
                turns = 0;
            } else if (dy > 0 && fabs(dx) <= 0.18 * dy) {
                turns = 1;
            } else if (dx < 0 && fabs(dy) <= 0.18 * -dx) {
                turns = 2;
            } else if (dy < 0 && fabs(dx) <= 0.18 * -dy) {
                turns = 3;
            } else {
                continue;
            }
            double determinant = fabs((double)matrix.a * matrix.d - (double)matrix.b * matrix.c);
            if (determinant > 0) {
                scale = sqrt(determinant);
            }
        }
        votes[turns]++;
        if (index < firstIndex[turns]) {
            firstIndex[turns] = index;
        }
        double originX = 0, originY = 0;
        float size = (float)(fabs(FPDFText_GetFontSize(text, index)) * scale);
        if (!(size > 0.5f) || !kpl_finite(size)) {
            size = 10.0f;
        }
        if (FPDFText_GetCharOrigin(text, index, &originX, &originY)) {
            float pageX = 0, pageY = 0;
            kpl_apply(toPage, originX, originY, &pageX, &pageY);
            float cross = turns % 2 == 0 ? pageY : pageX;  // across the direction the text runs
            if (lines[turns] == 0 || !(fabsf(cross - lastCross[turns]) <= 0.8f * size)) {
                lines[turns]++;
            }
            lastCross[turns] = cross;
        } else if (lines[turns] == 0) {
            lines[turns] = 1;
        }
    }
}

/// Picks the quarter turn the page is read in (`*mainTurns`) and the one other turn whose text is read in a frame
/// of its own (`*sideTurns`, -1 for none). Text that runs left to right is read whenever there is any: the page is
/// turned only for a group of two or more lines that has more lines and more characters than the left-to-right
/// text (a landscape page drawn turned), and then the left-to-right text becomes the side group, however little
/// there is, so no letters are lost. Otherwise a side group needs two or more lines and a fifth of the page's
/// characters (a page half set sideways). A single sideways line (a margin stamp, a watermark running up the
/// page) never turns the page and is never a side group, whatever share of the characters it holds. That includes
/// a page whose only text is that one line: the page stays upright and empty, so a scan under the stamp can be read.
static void kpl_choose_turns(const int votes[4], const int lines[4], int total, int *mainTurns, int *sideTurns) {
    int best = 0;
    if (votes[0] == 0) {
        for (int turns = 1; turns < 4; turns++) {
            if (lines[turns] >= 2 && (best == 0 || votes[turns] > votes[best])) {
                best = turns;
            }
        }
    } else {
        for (int turns = 1; turns < 4; turns++) {
            if (lines[turns] >= 2 && votes[turns] > votes[0] && lines[turns] > lines[0]
                && (best == 0 || votes[turns] > votes[best])) {
                best = turns;
            }
        }
    }
    int side = -1;
    if (best != 0 && votes[0] > 0) {
        side = 0;
    } else {
        for (int turns = 0; turns < 4; turns++) {
            if (turns != best && votes[turns] > 0 && lines[turns] >= 2 && 5 * votes[turns] >= total
                && (side < 0 || votes[turns] > votes[side])) {
                side = turns;
            }
        }
    }
    *mainTurns = best;
    *sideTurns = side;
}

/// Maps page space (width x height, y down) to the space of text that runs `quarterTurns` clockwise, so that text
/// runs left to right there. The result is width x height for an even count and height x width for an odd one.
static KPLAffine kpl_quarter_turn(int quarterTurns, float width, float height) {
    KPLAffine m = { 1, 0, 0, 1, 0, 0 };
    switch (quarterTurns) {
        case 1:  // text runs down the page: x' = y, y' = width - x
            m = (KPLAffine){ 0, -1, 1, 0, 0, width };
            break;
        case 2:  // upside down: x' = width - x, y' = height - y
            m = (KPLAffine){ -1, 0, 0, -1, width, height };
            break;
        case 3:  // text runs up the page: x' = height - y, y' = x
            m = (KPLAffine){ 0, 1, -1, 0, height, 0 };
            break;
        default:
            break;
    }
    return m;
}

static KPLError kpl_build_layout_frame(KPLPage *page, float documentPitch, int turned);

/// Empties a page that could not be read or laid out, keeping why.
static void kpl_page_clear(KPLPage *page, KPLError error) {
    free(page->chars);
    free(page->lines);
    free(page->blocks);
    free(page->vectors);
    page->chars = NULL;
    page->lines = NULL;
    page->blocks = NULL;
    page->vectors = NULL;
    page->charCount = page->lineCount = page->blockCount = page->vectorCount = 0;
    page->sideFirstBlock = page->sideBlockCount = 0;
    page->error = error;
}

/// Appends the characters, lines and blocks of `side` (laid out in its own frame) to `page`, before or after the
/// page's own, and takes over its fonts. `side` is left empty.
static KPLError kpl_page_merge_side(KPLPage *page, KPLPage *side, int sideFirst) {
    if (side->charCount == 0) {
        return KPL_OK;
    }
    size_t charCount = page->charCount + side->charCount;
    size_t lineCount = page->lineCount + side->lineCount;
    size_t blockCount = page->blockCount + side->blockCount;
    size_t fontCount = page->fontCount + side->fontCount;
    KPLChar *chars = kpl_malloc(charCount * sizeof(KPLChar));
    KPLLine *lines = kpl_malloc((lineCount + 1) * sizeof(KPLLine));
    KPLBlock *blocks = kpl_malloc((blockCount + 1) * sizeof(KPLBlock));
    KPLFont *fonts = kpl_malloc((fontCount + 1) * sizeof(KPLFont));
    if (chars == NULL || lines == NULL || blocks == NULL || fonts == NULL) {
        free(chars);
        free(lines);
        free(blocks);
        free(fonts);
        return KPL_ERR_MEMORY;
    }
    if (page->fontCount > 0) {
        memcpy(fonts, page->fonts, page->fontCount * sizeof(KPLFont));
    }
    if (side->fontCount > 0) {
        memcpy(fonts + page->fontCount, side->fonts, side->fontCount * sizeof(KPLFont));
    }
    int32_t fontOffset = (int32_t)page->fontCount;
    for (size_t index = 0; index < side->charCount; index++) {
        if (side->chars[index].font >= 0) {
            side->chars[index].font += fontOffset;
        }
    }
    const KPLPage *parts[2] = { sideFirst ? side : page, sideFirst ? page : side };
    size_t charAt = 0, lineAt = 0, blockAt = 0;
    for (int part = 0; part < 2; part++) {
        const KPLPage *from = parts[part];
        if (from->charCount > 0) {
            memcpy(chars + charAt, from->chars, from->charCount * sizeof(KPLChar));
        }
        for (size_t index = 0; index < from->lineCount; index++) {
            lines[lineAt + index] = from->lines[index];
            lines[lineAt + index].firstChar += charAt;
        }
        for (size_t index = 0; index < from->blockCount; index++) {
            blocks[blockAt + index] = from->blocks[index];
            blocks[blockAt + index].firstLine += lineAt;
        }
        charAt += from->charCount;
        lineAt += from->lineCount;
        blockAt += from->blockCount;
    }
    free(page->chars);
    free(page->lines);
    free(page->blocks);
    free(page->fonts);
    page->chars = chars;
    page->charCount = charCount;
    page->lines = lines;
    page->lineCount = lineCount;
    page->sideFirstBlock = sideFirst ? 0 : page->blockCount;
    page->sideBlockCount = side->blockCount;
    page->sideBox = side->pageBox;
    page->blocks = blocks;
    page->blockCount = blockCount;
    page->fonts = fonts;
    page->fontCount = fontCount;
    free(side->fonts);  // the names now belong to `page`
    side->fonts = NULL;
    side->fontCount = 0;
    return KPL_OK;
}

/// Reads chars and vectors of one page into `page` (PDFium part, under the lock), then builds the layout.
///
/// The page is read in the direction its text runs (a landscape page drawn turned, without /Rotate, is turned so
/// that text runs left to right; see kpl_choose_turns). Text running in one other quarter-turn direction is read in
/// its own frame too (a page half set sideways, or the upright text of a turned page): its lines and blocks follow
/// (or, when it comes first in the text stream, precede) the main ones, with their boxes in that frame, and the page
/// records which blocks they are (`sideFirstBlock`, `sideBlockCount`, `sideBox`). Single sideways lines and text at
/// any other angle (margin stamps, watermarks) are left out.
static void kpl_load_page_into(KPLDocument *document, size_t pageIndex, KPLPage *page, float pitch) {
    kpl_lock();
    FPDF_PAGE pdfPage = FPDF_LoadPage(document->pdf, (int)pageIndex);
    if (pdfPage == NULL) {
        page->error = KPL_ERR_PAGE;
        kpl_unlock();
        return;
    }
    float width = FPDF_GetPageWidthF(pdfPage);
    float height = FPDF_GetPageHeightF(pdfPage);
    if (!(width > 0) || !(height > 0) || !kpl_finite(width) || !kpl_finite(height)) {
        FPDF_ClosePage(pdfPage);
        page->error = KPL_ERR_PAGE;
        kpl_unlock();
        return;
    }
    page->pageBox.x0 = 0;
    page->pageBox.y0 = 0;
    page->pageBox.x1 = width;
    page->pageBox.y1 = height;
    KPLAffine pageSpace = kpl_page_affine(pdfPage, width, height);
    KPLAffine toPage = pageSpace;

    KPLError error = KPL_OK;
    int quarterTurns = 0;
    int sideTurns = -1;
    int sideFirst = 0;
    KPLPage *side = NULL;
    FPDF_TEXTPAGE text = FPDFText_LoadPage(pdfPage);
    if (text == NULL) {
        error = KPL_ERR_PAGE;
    } else {
        int votes[4];
        int lineCounts[4];
        int firstIndex[4];
        int total = 0;
        kpl_quarter_turn_votes(text, &pageSpace, votes, lineCounts, firstIndex, &total);
        kpl_choose_turns(votes, lineCounts, total, &quarterTurns, &sideTurns);
        if (quarterTurns != 0) {
            KPLAffine turn = kpl_quarter_turn(quarterTurns, width, height);
            toPage = kpl_multiply(&pageSpace, &turn);
            if (quarterTurns % 2 != 0) {
                page->pageBox.x1 = height;
                page->pageBox.y1 = width;
            }
        }
        error = kpl_read_chars(page, text, &toPage);
        if (error == KPL_OK && sideTurns >= 0) {
            side = kpl_calloc(1, sizeof(KPLPage));
            if (side == NULL) {
                error = KPL_ERR_MEMORY;
            } else {
                KPLAffine turn = kpl_quarter_turn(sideTurns, width, height);
                KPLAffine toSide = kpl_multiply(&pageSpace, &turn);
                side->pageBox.x1 = sideTurns % 2 != 0 ? height : width;
                side->pageBox.y1 = sideTurns % 2 != 0 ? width : height;
                error = kpl_read_chars(side, text, &toSide);
                sideFirst = firstIndex[sideTurns] < firstIndex[quarterTurns];
            }
        }
        FPDFText_ClosePage(text);
    }

    if (error == KPL_OK) {
        KPLVectorList list = { NULL, 0, 0 };
        int objectCount = FPDFPage_CountObjects(pdfPage);
        for (int index = 0; index < objectCount; index++) {
            FPDF_PAGEOBJECT object = FPDFPage_GetObject(pdfPage, index);
            if (object != NULL && !kpl_collect_vectors(object, &toPage, &list, 0)) {
                error = KPL_ERR_MEMORY;
                break;
            }
        }
        page->vectors = list.items;
        page->vectorCount = list.count;
    }
    FPDF_ClosePage(pdfPage);
    kpl_unlock();

    if (error == KPL_OK) {
        error = kpl_build_layout_frame(page, pitch, quarterTurns != 0);
    }
    if (error == KPL_OK && side != NULL) {
        error = kpl_build_layout_frame(side, pitch, sideTurns != 0);
        if (error == KPL_OK) {
            error = kpl_page_merge_side(page, side, sideFirst);
        }
    }
    kpl_page_free(side);
    if (error != KPL_OK) {
        // An unreadable page is an empty page that says why. For KPL_ERR_MEMORY that is only for this file's callers
        // (kpl_document_load_page, the pitch estimate), which fail instead of handing such a page on.
        kpl_page_clear(page, error);
    }
}

// MARK: - Layout: characters -> lines

static int kpl_char_is_space(const KPLChar *ch) {
    return kpl_is_whitespace(ch->code);
}

/// Makes a character's box usable for measurement, whatever the PDF said. A box with right < left, an absurd
/// width, a missing height, or a position far from its own baseline is rebuilt from the baseline and size.
static void kpl_sanitize_char(KPLChar *ch, const KPLChar *previous) {
    if (!(ch->size > 0.1f) || !kpl_finite(ch->size)) {
        ch->size = previous != NULL ? previous->size : 10.0f;
    }
    if (!kpl_finite(ch->baseline)) {
        ch->baseline = previous != NULL ? previous->baseline : 0.0f;
    }
    float size = ch->size;
    KPLRect *box = &ch->box;
    float width = box->x1 - box->x0;
    // A letter with no width at all (a glyph whose box the font leaves empty) gets a nominal half-em, so the gap to
    // the next letter is not mistaken for a word space; whitespace may legitimately be zero wide.
    int zeroWidthLetter = width < 0.01f && !kpl_is_whitespace(ch->code);
    int badHorizontal = !kpl_finite(box->x0) || !kpl_finite(box->x1) || width < 0.0f || width > 4.0f * size
        || zeroWidthLetter;
    if (badHorizontal) {
        float start = kpl_finite(box->x0) ? box->x0 : (previous != NULL ? previous->box.x1 : 0.0f);
        if (previous != NULL && fabsf(previous->baseline - ch->baseline) <= 0.3f * size
            && !kpl_is_strong_rtl(ch->code) && !kpl_is_strong_rtl(previous->code)
            && (start < previous->box.x0 || start > previous->box.x1 + 4.0f * size)) {
            start = previous->box.x1;  // an x that makes no sense next to its neighbour
        }
        box->x0 = start;
        box->x1 = start + 0.5f * size;
        ch->flags |= KPL_CHAR_BOX_REPAIRED;
    }
    float height = box->y1 - box->y0;
    int farFromBaseline = !(box->y0 <= ch->baseline + 0.5f * size) || !(box->y1 >= ch->baseline - 0.5f * size);
    if (!kpl_finite(box->y0) || !kpl_finite(box->y1) || height < 0.3f * size || height > 3.0f * size
        || farFromBaseline) {
        box->y0 = ch->baseline - 0.88f * size;
        box->y1 = ch->baseline + 0.25f * size;
        ch->flags |= KPL_CHAR_BOX_REPAIRED;
    }
    // The advance extent is only trusted when it is sane and agrees with the glyph's box; else `box` is used.
    float advance = ch->advanceX1 - ch->advanceX0;
    if (!kpl_finite(ch->advanceX0) || !kpl_finite(ch->advanceX1) || !(advance > 0.01f) || advance > 4.0f * size
        || box->x0 > ch->advanceX1 + size || box->x1 < ch->advanceX0 - size) {
        ch->advanceX0 = 0.0f;
        ch->advanceX1 = 0.0f;
    }
}

// Marks used only while lines are built; kpl_finish_line clears them, so they never reach a caller.
#define KPL_HINT_SPACE (1u << 28)     // PDFium put a generated space just before this character in the stream
#define KPL_HINT_BREAK (1u << 29)     // PDFium put a line break just before it
#define KPL_HINT_INSERTED (1u << 30)  // placed into its line by position, out of stream order (see kpl_build_lines)
#define KPL_HINTS (KPL_HINT_SPACE | KPL_HINT_BREAK | KPL_HINT_INSERTED)
// Marks kpl_finish_line leaves on a line's first and last characters for kpl_join_drop_caps, which needs to know
// whether whitespace (a space glyph, or PDFium's space hint) stood there before it was trimmed: a drop cap that is a
// one-letter word ("I", "A") is followed by one. kpl_build_layout_frame clears them, so they never reach a caller.
#define KPL_EDGE_SPACE_BEFORE (1u << 26)
#define KPL_EDGE_SPACE_AFTER (1u << 27)
#define KPL_EDGE_MARKS (KPL_EDGE_SPACE_BEFORE | KPL_EDGE_SPACE_AFTER)

/// Left and right of a character's advance (falls back to its box).
static float kpl_advance_x0(const KPLChar *ch) {
    return ch->advanceX1 > ch->advanceX0 ? ch->advanceX0 : ch->box.x0;
}

static float kpl_advance_x1(const KPLChar *ch) {
    return ch->advanceX1 > ch->advanceX0 ? ch->advanceX1 : ch->box.x1;
}

/// The empty space between two neighbouring characters, measured between their advances: rightward when `ch` sits
/// right of `previous`, leftward when it sits left of it (right-to-left text). Negative when they overlap.
static float kpl_char_gap(const KPLChar *previous, const KPLChar *ch) {
    float previousCentre = (previous->box.x0 + previous->box.x1) * 0.5f;
    float centre = (ch->box.x0 + ch->box.x1) * 0.5f;
    if (centre >= previousCentre) {
        return kpl_advance_x0(ch) - kpl_advance_x1(previous);
    }
    return kpl_advance_x0(previous) - kpl_advance_x1(ch);
}

// MARK: - Layout: column evidence

/// A run: characters that follow one another in the text stream on one baseline, with their horizontal extent. Runs
/// are what PDFium's stream says is drawn together, before any line is split; they are the evidence for and
/// against a column gutter (see kpl_column_gutter). A run ends at an empty wide gap (see kpl_build_run_index);
/// [wholeX0, wholeX1] is the extent of all the runs drawn one after another on its baseline without a break in the
/// stream, so a line drawn across a wide gap (a verse line with a caesura, or two columns drawn row by row) is two
/// runs that share one whole extent.
typedef struct {
    float x0;
    float x1;
    float wholeX0;
    float wholeX1;
    float baseline;
    float size;
} KPLRun;

/// The page's runs, sorted by baseline.
typedef struct {
    KPLRun *runs;
    size_t count;
} KPLRunIndex;

static int kpl_compare_run_baselines(const void *a, const void *b) {
    float x = ((const KPLRun *)a)->baseline;
    float y = ((const KPLRun *)b)->baseline;
    return (x > y) - (x < y);
}

/// Whether two characters sit on one baseline, allowing a superscript or subscript (smaller type, shifted by less
/// than about half the larger size).
static int kpl_same_baseline(float baselineA, float sizeA, float baselineB, float sizeB) {
    float larger = kpl_maxf(sizeA, sizeB);
    float smaller = kpl_minf(sizeA, sizeB);
    float shift = fabsf(baselineA - baselineB);
    return shift <= 0.3f * larger || (smaller < 0.85f * larger && shift <= 0.6f * larger);
}

static int kpl_is_line_break_code(uint32_t code) {
    return code == '\r' || code == '\n';
}

/// Whether a raw character's box and size can be measured (see kpl_build_run_index).
static int kpl_measurable(const KPLChar *ch) {
    float width = ch->box.x1 - ch->box.x0;
    return kpl_finite(ch->size) && ch->size > 0.1f && kpl_finite(ch->baseline) && kpl_finite(ch->box.x0)
        && kpl_finite(ch->box.x1) && width >= 0.0f && width <= 4.0f * ch->size;
}

/// The widest a gap between two letters on one baseline may be and still be a word space (or letter spacing), in
/// em: anything wider is a candidate column gutter (see kpl_continues_line) and ends a run (kpl_build_run_index).
#define KPL_WIDE_GAP_EM 2.5f
/// How many runs near a candidate gutter are looked at (those on the gap's own baseline included), and how many
/// characters around it are read (for the extent of the text after it, whether a side is a page number, or the line's
/// other word spaces), at most. A page that crowds more runs than that around one baseline gives no evidence, and its
/// line is kept whole.
#define KPL_GUTTER_RUN_LIMIT 256u
#define KPL_GUTTER_LOOKAHEAD 256u

/// The whitespace glyphs the PDF drew between two letters, for telling a gap that the line goes on across (a
/// stretched justified line, spaces typed to line text up) from an empty one: their joined horizontal extent, how
/// many there are, and whether one is a tab.
typedef struct {
    float x0;
    float x1;
    int any;
    int count;
    int tab;
} KPLSpaceCover;

static void kpl_space_cover_reset(KPLSpaceCover *cover) {
    cover->any = 0;
    cover->count = 0;
    cover->tab = 0;
}

/// Adds a whitespace glyph's extent (its box joined with its advance, where they make sense) to `cover`. Read from the
/// character as PDFium gave it, before kpl_sanitize_char: a space stretched by word spacing may be wider than any
/// letter, and a box too wide for its line only keeps that line whole.
static void kpl_space_cover_add(KPLSpaceCover *cover, const KPLChar *ch) {
    if (!kpl_finite(ch->box.x0) || !kpl_finite(ch->box.x1) || !(ch->box.x1 >= ch->box.x0)) {
        return;
    }
    float x0 = ch->box.x0;
    float x1 = ch->box.x1;
    if (kpl_finite(ch->advanceX0) && kpl_finite(ch->advanceX1) && ch->advanceX1 > ch->advanceX0) {
        x0 = kpl_minf(x0, ch->advanceX0);
        x1 = kpl_maxf(x1, ch->advanceX1);
    }
    if (!cover->any) {
        cover->x0 = x0;
        cover->x1 = x1;
        cover->any = 1;
    } else {
        cover->x0 = kpl_minf(cover->x0, x0);
        cover->x1 = kpl_maxf(cover->x1, x1);
    }
    cover->count++;
    cover->tab |= ch->code == '\t';
}

/// Whether the line through raw stream index `at` (a letter just after a wide gap `width` across) has another word
/// space as wide, within half an em or a tenth of the gap: a drawn whitespace glyph between two of its letters
/// followed by an empty gap of that width. Word spacing (Tw) widens every space of a justified line by the same
/// amount, but PDFium reports each space glyph with its natural width, so a stretched line looks like a line's
/// trailing space followed by a gutter; only its other stretched spaces tell it apart. Reads at most
/// KPL_GUTTER_LOOKAHEAD characters before and after `at` on its baseline, so it stays linear.
static int kpl_equal_space_gap(const KPLChar *chars, size_t count, size_t at, float width, float size) {
    const KPLChar *anchor = &chars[at];
    float tolerance = kpl_maxf(0.5f * size, 0.1f * width);
    size_t first = at;
    for (size_t read = 0; first > 0 && read < KPL_GUTTER_LOOKAHEAD; read++) {
        const KPLChar *other = &chars[first - 1];
        if (kpl_is_line_break_code(other->code)) {
            break;
        }
        if ((other->flags & (KPL_CHAR_GENERATED | KPL_CHAR_ROTATED)) == 0 && !kpl_char_is_space(other)
            && kpl_measurable(other)
            && !kpl_same_baseline(anchor->baseline, anchor->size, other->baseline, other->size)) {
            break;
        }
        first--;
    }
    const KPLChar *letter = NULL;
    int spaced = 0;
    for (size_t next = first; next < count && (next <= at || next - at <= KPL_GUTTER_LOOKAHEAD); next++) {
        const KPLChar *other = &chars[next];
        if (next > at && kpl_is_line_break_code(other->code)) {
            break;
        }
        if ((other->flags & (KPL_CHAR_GENERATED | KPL_CHAR_ROTATED)) != 0) {
            continue;
        }
        if (kpl_char_is_space(other)) {
            spaced = letter != NULL;
            continue;
        }
        if (!kpl_measurable(other)) {
            continue;
        }
        if (!kpl_same_baseline(anchor->baseline, anchor->size, other->baseline, other->size)) {
            if (next > at) {
                break;
            }
            letter = NULL;
            spaced = 0;
            continue;
        }
        if (letter != NULL && spaced && next != at) {
            float gap = kpl_maxf(other->box.x0 - letter->box.x1, letter->box.x0 - other->box.x1);
            if (fabsf(gap - width) <= tolerance) {
                return 1;
            }
        }
        letter = other;
        spaced = 0;
    }
    return 0;
}

/// Whether whitespace glyphs drawn in the empty band [gapStart, gapEnd] between two letters on one baseline (raw
/// stream index `at` is the letter after it) show that the line goes on across it, so it is no gutter: they fill most
/// of it (a space the PDF stretched); there are several, or a tab; one stands inside the gap, away from both of its
/// ends; or one space glyph stands against an end of it (as a word processor draws one at the end of every line)
/// and its line has other word spaces stretched as wide (a justified line, see kpl_equal_space_gap).
static int kpl_space_rules_out_gap(const KPLSpaceCover *cover, float gapStart, float gapEnd, float size,
                                   const KPLChar *chars, size_t count, size_t at) {
    if (!cover->any || !(gapEnd > gapStart)) {
        return 0;
    }
    float width = gapEnd - gapStart;
    float covered = kpl_minf(cover->x1, gapEnd) - kpl_maxf(cover->x0, gapStart);
    if (covered > 0.5f * width || cover->count > 1 || cover->tab) {
        return 1;
    }
    float slack = 0.5f * size;
    if (cover->x0 > gapStart + slack && cover->x1 < gapEnd - slack) {
        return 1;
    }
    return kpl_equal_space_gap(chars, count, at, width, size);
}

/// Gives every run in [first, count) the whole extent [x0, x1] (see KPLRun).
static void kpl_set_whole(KPLRunIndex *index, size_t first, float x0, float x1) {
    for (size_t at = first; at < index->count; at++) {
        index->runs[at].wholeX0 = x0;
        index->runs[at].wholeX1 = x1;
    }
}

/// Collects the runs of the page's own (not generated, not rotated) characters. A run ends at another baseline and
/// at an empty gap of more than KPL_WIDE_GAP_EM between the run so far and the next letter, the same test the line
/// splitter uses (so two columns drawn row by row, each baseline's left text then its right text, give two runs per
/// row, not one spanning the gutter); a gap that drawn whitespace shows the line going on across does not end it
/// (kpl_space_rules_out_gap). Whitespace extends no run. A character whose box or size makes no sense is skipped.
/// Returns 0 on memory failure.
static int kpl_build_run_index(const KPLPage *page, KPLRunIndex *index) {
    index->runs = NULL;
    index->count = 0;
    size_t capacity = 0;
    int open = 0;
    KPLRun run = { 0, 0, 0, 0, 0, 0 };
    size_t wholeFirst = 0;           // the first run of the stream's unbroken stretch on this baseline
    float wholeX0 = 0.0f, wholeX1 = 0.0f;
    KPLSpaceCover spaces = { 0, 0, 0, 0, 0 };  // whitespace drawn since the run's last letter
    for (size_t at = 0; at < page->charCount; at++) {
        const KPLChar *ch = &page->chars[at];
        if ((ch->flags & (KPL_CHAR_GENERATED | KPL_CHAR_ROTATED)) != 0) {
            continue;
        }
        if (kpl_char_is_space(ch)) {
            kpl_space_cover_add(&spaces, ch);
            continue;
        }
        if (!kpl_measurable(ch)) {
            continue;
        }
        float size = ch->size;
        int sameBaseline = open && kpl_same_baseline(run.baseline, run.size, ch->baseline, size);
        if (sameBaseline) {
            float gapStart = 0.0f, gapEnd = 0.0f;
            if (ch->box.x0 > run.x1) {
                gapStart = run.x1;
                gapEnd = ch->box.x0;
            } else if (ch->box.x1 < run.x0) {
                gapStart = ch->box.x1;
                gapEnd = run.x0;
            }
            float larger = kpl_maxf(run.size, size);
            int far = gapEnd - gapStart > KPL_WIDE_GAP_EM * larger
                && !kpl_space_rules_out_gap(&spaces, gapStart, gapEnd, larger, page->chars, page->charCount, at);
            kpl_space_cover_reset(&spaces);
            wholeX0 = kpl_minf(wholeX0, ch->box.x0);
            wholeX1 = kpl_maxf(wholeX1, ch->box.x1);
            if (!far) {
                run.x0 = kpl_minf(run.x0, ch->box.x0);
                run.x1 = kpl_maxf(run.x1, ch->box.x1);
                continue;
            }
        }
        kpl_space_cover_reset(&spaces);
        if (open) {
            if (!kpl_reserve((void **)&index->runs, &capacity, index->count + 1, sizeof(KPLRun))) {
                return 0;
            }
            index->runs[index->count++] = run;
        }
        if (!sameBaseline) {
            if (open) {
                kpl_set_whole(index, wholeFirst, wholeX0, wholeX1);
            }
            wholeFirst = index->count;
            wholeX0 = ch->box.x0;
            wholeX1 = ch->box.x1;
        }
        run.x0 = ch->box.x0;
        run.x1 = ch->box.x1;
        run.baseline = ch->baseline;
        run.size = size;
        open = 1;
    }
    if (open) {
        if (!kpl_reserve((void **)&index->runs, &capacity, index->count + 1, sizeof(KPLRun))) {
            return 0;
        }
        index->runs[index->count++] = run;
        kpl_set_whole(index, wholeFirst, wholeX0, wholeX1);
    }
    if (index->count > 1) {
        qsort(index->runs, index->count, sizeof(KPLRun), kpl_compare_run_baselines);
    }
    return 1;
}

/// A block set on tab stops (dialogue after a speaker's name, a contents list, verse with a caesura) has text on both
/// sides of the gap on its neighbouring lines too, like two columns drawn row by row. Columns of prose are told
/// from it by width: the widest text on each side, over those lines, is at least KPL_COLUMN_MIN_WIDTH_EM, or
/// KPL_GRID_MIN_WIDTH_EM where every one of those lines is cut in three or more pieces (three or more columns).
#define KPL_COLUMN_MIN_WIDTH_EM 8.5f
#define KPL_GRID_MIN_WIDTH_EM 4.25f
/// Lines drawn across the gap in one go (verse with a wide caesura, or columns drawn row by row) count as columns
/// only where both edges facing the gap line up like justified columns: on at least two of the lines and two thirds
/// of them (the gap's own line included), within KPL_JUSTIFIED_EDGE_EM of the edge.
#define KPL_JUSTIFIED_EDGE_EM 0.3f
/// A running head or foot is the page's top or bottom line, within KPL_RUNNING_HEAD_BAND of that edge of the page and
/// cut in at most KPL_RUNNING_HEAD_PIECES pieces, that does not have a chapter heading's shape
/// (kpl_chapter_heading_shape: "3 ⇥ The Fall"). It is split at a gap of at least
/// KPL_RUNNING_HEAD_GAP_EM when it stands at least KPL_RUNNING_HEAD_SPACE_EM from the body and either lies in the
/// page's outer margin band (KPL_TOP_MARGIN_BAND, KPL_BOTTOM_MARGIN_BAND) or is "head-like": one side of the gap is a
/// 1–4 digit page number, and neither character next to the gap is bold or set larger than KPL_RUNNING_HEAD_MAX_SIZE
/// times the body size or the size of the body line next to it. A head-like line set closer to the body, as word
/// processors set a header by default, is split at a gap of at least KPL_RUNNING_HEAD_NUMBER_GAP_EM (a footnote's
/// number stands closer to its text) when it is cut in at most KPL_RUNNING_HEAD_CLOSE_PIECES pieces and stands from
/// the body by at least the body's own line step there plus KPL_RUNNING_HEAD_MARGIN_EM (and at least
/// KPL_RUNNING_HEAD_CLEAR_EM), so a body line at the body's own spacing never counts; a line with its number first
/// takes this closer rule only where the text measure is known (kpl_body_metrics).
#define KPL_RUNNING_HEAD_BAND 0.12f
#define KPL_RUNNING_HEAD_SPACE_EM 2.5f
#define KPL_RUNNING_HEAD_CLEAR_EM 1.5f
#define KPL_RUNNING_HEAD_MARGIN_EM 0.3f
#define KPL_RUNNING_HEAD_MAX_SIZE 1.15f
#define KPL_RUNNING_HEAD_GAP_EM 6.0f
#define KPL_RUNNING_HEAD_NUMBER_GAP_EM 3.5f
#define KPL_RUNNING_HEAD_PIECES 3u
#define KPL_RUNNING_HEAD_CLOSE_PIECES 2u
#define KPL_RUNNING_HEAD_EDGE_EM 1.5f
#define KPL_RUNNING_HEAD_CENTRE_EM 2.0f
#define KPL_RUNNING_HEAD_STEP_SCAN 64u

/// Context for telling a column gutter from a wide gap inside a line: the page's runs, its characters in stream
/// order (for reading how far the text after a gap reaches), and its page box (for the margin bands).
typedef struct {
    KPLRunIndex runs;
    const KPLChar *chars;
    size_t charCount;
    KPLRect pageBox;
    float bodySize;   // the size that covers the middle of the page's text, by width (0 when unknown)
    float bodyLeft;   // the text measure: a low percentile of where runs start (0 and 0 when unknown)
    float bodyRight;  // and a high percentile of where they end
} KPLGutterContext;

typedef struct {
    float size;
    float width;
} KPLSizeWeight;

static int kpl_compare_size_weights(const void *a, const void *b) {
    float x = ((const KPLSizeWeight *)a)->size;
    float y = ((const KPLSizeWeight *)b)->size;
    return (x > y) - (x < y);
}

/// Fills in the body type size (the size that covers the middle of the page's text, by width) and the text measure
/// (the 10th percentile of where the page's runs start and the 90th of where they end, from at least six runs). Each
/// stays 0 when the page has too little text to tell. Returns 0 when memory runs out.
static int kpl_body_metrics(KPLGutterContext *context) {
    const KPLRunIndex *index = &context->runs;
    context->bodySize = 0.0f;
    context->bodyLeft = 0.0f;
    context->bodyRight = 0.0f;
    if (index->count == 0) {
        return 1;
    }
    KPLSizeWeight *weights = kpl_malloc(index->count * sizeof(KPLSizeWeight));
    float *starts = kpl_malloc(index->count * sizeof(float));
    float *ends = kpl_malloc(index->count * sizeof(float));
    if (weights == NULL || starts == NULL || ends == NULL) {
        free(weights);
        free(starts);
        free(ends);
        return 0;
    }
    double total = 0.0;
    size_t n = 0;
    for (size_t i = 0; i < index->count; i++) {
        float x0 = index->runs[i].x0;
        float x1 = index->runs[i].x1;
        float width = x1 - x0;
        float size = index->runs[i].size;
        if (width > 0.0f && size > 0.0f && isfinite(width) && isfinite(size)) {
            weights[n].size = size;
            weights[n].width = width;
            starts[n] = x0;
            ends[n] = x1;
            total += width;
            n++;
        }
    }
    if (n > 0) {
        qsort(weights, n, sizeof(KPLSizeWeight), kpl_compare_size_weights);
        double half = total / 2.0, seen = 0.0;
        for (size_t i = 0; i < n; i++) {
            seen += weights[i].width;
            if (seen >= half) {
                context->bodySize = weights[i].size;
                break;
            }
        }
    }
    if (n >= 6) {
        qsort(starts, n, sizeof(float), kpl_compare_float);
        qsort(ends, n, sizeof(float), kpl_compare_float);
        context->bodyLeft = starts[n / 10];
        context->bodyRight = ends[n - 1 - n / 10];
    }
    free(weights);
    free(starts);
    free(ends);
    return 1;
}

/// The horizontal extent of the text that starts at stream index `at` (the character after a wide gap) and goes on
/// along its baseline, away from the gap, until a line break, another baseline, a move back across the gap or
/// another gap of more than KPL_WIDE_GAP_EM.
static void kpl_part_extent(const KPLGutterContext *context, size_t at, const KPLChar *ch, float gutterStart,
                            float gutterEnd, int rtl, float *outX0, float *outX1) {
    float x0 = ch->box.x0;
    float x1 = ch->box.x1;
    size_t read = 0;
    for (size_t next = at + 1; next < context->charCount && read < KPL_GUTTER_LOOKAHEAD; next++, read++) {
        const KPLChar *other = &context->chars[next];
        if (kpl_is_line_break_code(other->code)) {
            break;
        }
        if ((other->flags & (KPL_CHAR_GENERATED | KPL_CHAR_ROTATED)) != 0 || kpl_char_is_space(other)
            || !kpl_measurable(other)) {
            continue;
        }
        if (!kpl_same_baseline(ch->baseline, ch->size, other->baseline, other->size)) {
            break;
        }
        float size = kpl_maxf(ch->size, other->size);
        if (!rtl && (other->box.x0 < gutterEnd - 0.2f * size || other->box.x0 - x1 > KPL_WIDE_GAP_EM * size)) {
            break;
        }
        if (rtl && (other->box.x1 > gutterStart + 0.2f * size || x0 - other->box.x1 > KPL_WIDE_GAP_EM * size)) {
            break;
        }
        x0 = kpl_minf(x0, other->box.x0);
        x1 = kpl_maxf(x1, other->box.x1);
    }
    *outX0 = x0;
    *outX1 = x1;
}

/// Reads one character of a would-be page number into `state`: returns 0 as soon as `code` cannot be part of one.
/// A page number is 1 to 4 digits, with at most a few dashes, dots and spaces around it ("17", "- 17 -", "17.").
/// Roman numerals are not read: "vi" or "li" may as well be a word.
typedef struct {
    int digits;
    int others;
} KPLNumberState;

static int kpl_number_add(KPLNumberState *state, uint32_t code) {
    if (code >= '0' && code <= '9') {
        state->digits++;
    } else if (code == '-' || code == '.' || code == 0x2013 || code == 0x2014) {
        state->others++;
    } else {
        return 0;
    }
    return state->digits <= 4 && state->others <= 4;
}

/// Whether the open line so far, [lineFirst, lastLetter] (the side before the gap), is only a page number.
static int kpl_line_is_page_number(const KPLChar *lineFirst, const KPLChar *lastLetter) {
    KPLNumberState state = { 0, 0 };
    size_t read = 0;
    for (const KPLChar *ch = lineFirst; ch <= lastLetter; ch++) {
        if (++read > KPL_GUTTER_LOOKAHEAD) {
            return 0;
        }
        if (!kpl_char_is_space(ch) && !kpl_number_add(&state, ch->code)) {
            return 0;
        }
    }
    return state.digits > 0;
}

/// Whether the text from stream index `at` to the end of its baseline (the side after the gap) is only a page
/// number.
static int kpl_rest_is_page_number(const KPLGutterContext *context, size_t at, const KPLChar *ch) {
    KPLNumberState state = { 0, 0 };
    for (size_t next = at; next < context->charCount && next - at < KPL_GUTTER_LOOKAHEAD; next++) {
        const KPLChar *other = &context->chars[next];
        if (kpl_is_line_break_code(other->code)) {
            return state.digits > 0;
        }
        if ((other->flags & (KPL_CHAR_GENERATED | KPL_CHAR_ROTATED)) != 0 || kpl_char_is_space(other)) {
            continue;
        }
        if (kpl_measurable(other) && !kpl_same_baseline(ch->baseline, ch->size, other->baseline, other->size)) {
            return state.digits > 0;
        }
        if (!kpl_number_add(&state, other->code)) {
            return 0;
        }
    }
    return context->charCount - at <= KPL_GUTTER_LOOKAHEAD && state.digits > 0;
}

/// The step from the body line on baseline index `near` (the line next to a page's top or bottom line) to the next
/// line of the same column further into the body (`direction` +1 going down the page, -1 going up): the first run
/// beyond it, more than half its size away, that overlaps the near line's extent. Reads at most
/// KPL_RUNNING_HEAD_STEP_SCAN runs; 0 when none is found. `*nearSize` gets the near line's largest size.
static float kpl_body_step(const KPLRunIndex *index, size_t near, int direction, float *nearSize) {
    const KPLRun *first = &index->runs[near];
    float lineX0 = first->x0, lineX1 = first->x1, lineSize = first->size;
    size_t at = near;
    size_t read = 0;
    // The near line's own runs.
    while (read < KPL_RUNNING_HEAD_STEP_SCAN) {
        if (direction > 0 ? at + 1 >= index->count : at == 0) {
            break;
        }
        const KPLRun *next = &index->runs[direction > 0 ? at + 1 : at - 1];
        if (fabsf(next->baseline - first->baseline) >= 0.5f * kpl_maxf(lineSize, next->size)) {
            break;
        }
        at = direction > 0 ? at + 1 : at - 1;
        read++;
        lineX0 = kpl_minf(lineX0, next->x0);
        lineX1 = kpl_maxf(lineX1, next->x1);
        lineSize = kpl_maxf(lineSize, next->size);
    }
    *nearSize = lineSize;
    while (read < KPL_RUNNING_HEAD_STEP_SCAN) {
        if (direction > 0 ? at + 1 >= index->count : at == 0) {
            break;
        }
        at = direction > 0 ? at + 1 : at - 1;
        read++;
        const KPLRun *run = &index->runs[at];
        float step = fabsf(run->baseline - first->baseline);
        if (step > 0.5f * lineSize && run->x0 < lineX1 && run->x1 > lineX0 && isfinite(step)) {
            return step;
        }
    }
    return 0.0f;
}

/// Whether the line on `baseline`, whose glyphs reach from `inkTop` to `inkBottom` (page space, y down), is the
/// page's top or bottom line of (upright) text standing apart from the body: within KPL_RUNNING_HEAD_BAND of that
/// edge of the page, with its baseline at least KPL_RUNNING_HEAD_SPACE_EM from the nearest other line's.
/// `outer` says it also lies in the page's outer margin band, where the paragraph rules take a line for page chrome.
/// `clear` says it stands from the body by at least the body's own line step there plus KPL_RUNNING_HEAD_MARGIN_EM
/// (and KPL_RUNNING_HEAD_CLEAR_EM), or KPL_RUNNING_HEAD_SPACE_EM when that step cannot be read; it is set for a line
/// in the band even when the line is not apart. `nearSize` gets the size of the body line next to it (0 if none).
static int kpl_edge_line_apart(const KPLGutterContext *context, float baseline, float size, float inkTop,
                               float inkBottom, int *outer, int *clear, float *nearSize) {
    const KPLRunIndex *index = &context->runs;
    *outer = 0;
    *clear = 0;
    *nearSize = 0.0f;
    float height = context->pageBox.y1 - context->pageBox.y0;
    if (index->count == 0 || !(height > 0.0f)) {
        return 0;
    }
    float reach = 0.5f * size;
    int top = index->runs[0].baseline >= baseline - reach;
    int bottom = index->runs[index->count - 1].baseline <= baseline + reach;
    // The nearest other line on the side of the body: the first run beyond `reach` below (top line) or above
    // (bottom line), found by binary search in the sorted runs.
    float space = INFINITY;
    float step = 0.0f;
    if (top && baseline - context->pageBox.y0 <= KPL_RUNNING_HEAD_BAND * height) {
        size_t lo = 0, hi = index->count;
        while (lo < hi) {
            size_t mid = lo + (hi - lo) / 2;
            if (index->runs[mid].baseline <= baseline + reach) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        if (lo < index->count) {
            space = index->runs[lo].baseline - baseline;
            step = kpl_body_step(index, lo, 1, nearSize);
        }
        *outer = inkBottom < context->pageBox.y0 + KPL_TOP_MARGIN_BAND * height;
    } else if (bottom && context->pageBox.y1 - baseline <= KPL_RUNNING_HEAD_BAND * height) {
        size_t lo = 0, hi = index->count;
        while (lo < hi) {
            size_t mid = lo + (hi - lo) / 2;
            if (index->runs[mid].baseline < baseline - reach) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        if (lo > 0) {
            space = baseline - index->runs[lo - 1].baseline;
            step = kpl_body_step(index, lo - 1, -1, nearSize);
        }
        *outer = inkTop > context->pageBox.y1 - KPL_BOTTOM_MARGIN_BAND * height;
    } else {
        return 0;
    }
    // `clear`: at least the body's own line step from the body, plus a clear margin (a header or footer set close
    // to the text, as word processors do by default). The step is read next to the line, in its column, so other
    // spacings elsewhere on the page (a block quote, a second column on other baselines) do not lower it.
    float clearSpace = step > 0.0f
        ? kpl_maxf(KPL_RUNNING_HEAD_CLEAR_EM * size, step + KPL_RUNNING_HEAD_MARGIN_EM * size)
        : KPL_RUNNING_HEAD_SPACE_EM * size;
    *clear = space >= clearSpace;
    return space >= KPL_RUNNING_HEAD_SPACE_EM * size;
}

/// Whether a line reaching from `lineX0` to `lineX1`, with a gap from `gapX0` to `gapX1`, has a chapter heading's
/// shape: a number first in reading order (`numberFirst`, at the left in a left-to-right line) and a title after the
/// gap that starts before the middle of the text measure and ends short of its far edge (by more than
/// KPL_RUNNING_HEAD_EDGE_EM), with neither the title nor the whole line centred on the measure (within
/// KPL_RUNNING_HEAD_CENTRE_EM), as "3 ⇥ The Fall". A running
/// head with its number first has its title at the far edge or centred ("17 ⇥ THE LANTERNS"); one with its number
/// last may stop at any tab stop. -1 when the number comes first but the measure is unknown (too few runs).
static int kpl_chapter_heading_shape(const KPLGutterContext *context, float lineX0, float lineX1, float gapX0,
                                     float gapX1, int numberFirst, int rtl, float size) {
    if (!numberFirst) {
        return 0;
    }
    float left = context->bodyLeft, right = context->bodyRight;
    if (!(right > left)) {
        return -1;
    }
    float edge = KPL_RUNNING_HEAD_EDGE_EM * size;
    float centre = KPL_RUNNING_HEAD_CENTRE_EM * size;
    float middle = 0.5f * (left + right);
    if (fabsf(0.5f * (lineX0 + lineX1) - middle) <= centre) {
        return 0;
    }
    if (rtl) {
        return gapX0 > middle && lineX0 > left + edge && fabsf(0.5f * (lineX0 + gapX0) - middle) > centre;
    }
    return gapX1 < middle && lineX1 < right - edge && fabsf(0.5f * (gapX1 + lineX1) - middle) > centre;
}

/// Counts the values among `values` within `tolerance` of `edge`.
static size_t kpl_count_near(const float *values, size_t count, float edge, float tolerance) {
    size_t near = 0;
    for (size_t index = 0; index < count; index++) {
        near += fabsf(values[index] - edge) <= tolerance;
    }
    return near;
}

/// Whether the wide gap between `lastLetter` and `ch` (stream index `at`) on one baseline, with no whitespace glyph
/// showing the line going on across it, is a column gutter. `lineFirst` is the open line's first character.
/// Justified lines, tab stops ("JOHN:" then speech), verse caesuras, contents lines without leaders and words spread
/// by positioning all leave such gaps inside one line, so a gap alone proves nothing, and where the evidence is
/// unclear the line is kept whole. The lines whose baselines lie within 4 em above and below decide:
///  - one of them runs across the gap (the lines of one paragraph): no gutter;
///  - some of them have text on both sides of the gap, and on one side all of it is narrower than
///    KPL_COLUMN_MIN_WIDTH_EM (a speaker's name, a page number, a half line of verse; KPL_GRID_MIN_WIDTH_EM when
///    they are all cut in three or more pieces): a block set on tab stops, no gutter;
///  - some of them have text on both sides that the stream draws in one go (row by row): verse with a caesura, or
///    columns drawn row by row. Only columns of justified text can be told from verse: they count as columns where
///    the edges facing the gap line up on both sides (KPL_JUSTIFIED_EDGE_EM); otherwise no gutter;
///  - otherwise it is a gutter when one of them starts or ends where the text after the gap starts or ends (a line
///    below may also start up to 3 em further in, for an indented first line): two columns.
/// A running head or foot has no such neighbours: it is split when it stands apart from the body at the page's top
/// or bottom edge, as the KPL_RUNNING_HEAD_* constants and kpl_edge_line_apart describe, so a page number can be told
/// from the head.
static int kpl_column_gutter(const KPLGutterContext *context, size_t at, const KPLChar *lineFirst,
                             const KPLChar *lastLetter, const KPLChar *ch, int rtl) {
    const KPLRunIndex *index = &context->runs;
    if (index->count == 0) {
        return 0;
    }
    float size = kpl_maxf(lastLetter->size, ch->size);
    float gutterStart = rtl ? ch->box.x1 : lastLetter->box.x1;
    float gutterEnd = rtl ? lastLetter->box.x0 : ch->box.x0;
    float baseline = ch->baseline;
    float low = baseline - 4.0f * size;
    float high = baseline + 4.0f * size;
    // First run at or below `low` in sorted order.
    size_t lo = 0, hi = index->count;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        if (index->runs[mid].baseline < low) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    float partX0 = 0.0f, partX1 = 0.0f;
    kpl_part_extent(context, at, ch, gutterStart, gutterEnd, rtl, &partX0, &partX1);
    float partStart = rtl ? partX1 : partX0;
    int aligned = 0;
    int crossed = 0;
    // Lines with text on both sides of the gap, and the widest text next to the gap on each side over them.
    size_t twoSided = 0;
    size_t grid = 0;  // of them, lines cut in three or more pieces
    float widestLeft = 0.0f, widestRight = 0.0f;
    // Of them, lines the stream draws across the gap in one go, with the edges facing the gap (this line's first).
    float leftEdges[KPL_GUTTER_RUN_LIMIT + 1];
    float rightEdges[KPL_GUTTER_RUN_LIMIT + 1];
    size_t stitched = 0;
    leftEdges[0] = gutterStart;
    rightEdges[0] = gutterEnd;
    // This line's own pieces (runs on its baseline that do not overlap), up to one more than a running head has.
    float pieceX0[KPL_RUNNING_HEAD_PIECES + 1];
    float pieceX1[KPL_RUNNING_HEAD_PIECES + 1];
    size_t pieces = 0;
    // The line being read: its baseline, and the widths of its runs nearest the gap on the left and the right.
    int rowOpen = 0;
    int rowStitched = 0;
    size_t rowRuns = 0;
    float rowBaseline = 0.0f;
    float rowLeftEnd = -INFINITY, rowLeftWidth = -1.0f;
    float rowRightStart = INFINITY, rowRightWidth = -1.0f;
    size_t looked = 0;
    for (size_t runAt = lo; runAt <= index->count; runAt++) {
        const KPLRun *run = runAt < index->count ? &index->runs[runAt] : NULL;
        if (run != NULL && run->baseline > high) {
            run = NULL;
        }
        if (rowOpen && (run == NULL || fabsf(run->baseline - rowBaseline) >= 0.3f * size)) {
            if (rowLeftWidth >= 0.0f && rowRightWidth >= 0.0f) {
                twoSided++;
                grid += rowRuns >= 3;
                widestLeft = kpl_maxf(widestLeft, rowLeftWidth);
                widestRight = kpl_maxf(widestRight, rowRightWidth);
                if (rowStitched) {
                    stitched++;
                    leftEdges[stitched] = rowLeftEnd;
                    rightEdges[stitched] = rowRightStart;
                }
            }
            rowOpen = 0;
            rowStitched = 0;
            rowRuns = 0;
            rowLeftEnd = -INFINITY;
            rowLeftWidth = -1.0f;
            rowRightStart = INFINITY;
            rowRightWidth = -1.0f;
        }
        if (run == NULL) {
            break;
        }
        if (++looked > KPL_GUTTER_RUN_LIMIT) {
            return 0;  // every run read counts, this line's own too, so a crowded baseline stays linear
        }
        if (fabsf(run->baseline - baseline) < 0.5f * size) {
            // This line's own run (or one drawn over it): one more piece unless it overlaps one already counted.
            size_t piece = 0;
            while (piece < pieces && (run->x0 > pieceX1[piece] || run->x1 < pieceX0[piece])) {
                piece++;
            }
            if (piece < pieces) {
                pieceX0[piece] = kpl_minf(pieceX0[piece], run->x0);
                pieceX1[piece] = kpl_maxf(pieceX1[piece], run->x1);
            } else if (pieces <= KPL_RUNNING_HEAD_PIECES) {
                pieceX0[pieces] = run->x0;
                pieceX1[pieces] = run->x1;
                pieces++;
            }
            continue;
        }
        if (!rowOpen) {
            rowOpen = 1;
            rowBaseline = run->baseline;
        }
        rowRuns++;
        int left = run->x1 < gutterEnd - 0.25f * size;
        int right = run->x0 > gutterStart + 0.25f * size;
        if (left && right) {
            // A short run inside the gap belongs with the text before it: the gap's own line may end short there
            // (the last line of a paragraph), while the text after the gap starts a line where its column starts.
            left = !rtl;
            right = rtl;
        }
        if (!left && !right) {
            crossed = 1;  // a neighbouring line runs across the gap: one block of text, not two columns
            continue;
        }
        if (run->wholeX0 < gutterStart + 0.25f * size && run->wholeX1 > gutterEnd - 0.25f * size) {
            rowStitched = 1;  // drawn in one go with text on the other side of the gap
        }
        if (left && run->x1 > rowLeftEnd) {
            rowLeftEnd = run->x1;
            rowLeftWidth = run->x1 - run->x0;
        }
        if (right && run->x0 < rowRightStart) {
            rowRightStart = run->x0;
            rowRightWidth = run->x1 - run->x0;
        }
        float runStart = rtl ? run->x1 : run->x0;
        float inset = rtl ? runStart - partStart : partStart - runStart;  // how far the part sits inside the run
        int edges = fabsf(run->x0 - partX0) <= 0.5f * size || fabsf(run->x1 - partX1) <= 0.5f * size;
        if (edges || (run->baseline > baseline && inset > 0.0f && inset <= 3.0f * size)) {
            aligned = 1;
        }
    }
    float columnWidth = (grid == twoSided ? KPL_GRID_MIN_WIDTH_EM : KPL_COLUMN_MIN_WIDTH_EM) * size;
    if (twoSided > 0 && (widestLeft < columnWidth || widestRight < columnWidth)) {
        return 0;  // a block set on tab stops
    }
    float inkTop = kpl_minf(lastLetter->box.y0, ch->box.y0);
    float inkBottom = kpl_maxf(lastLetter->box.y1, ch->box.y1);
    float gap = gutterEnd - gutterStart;
    if (pieces <= KPL_RUNNING_HEAD_PIECES && gap >= KPL_RUNNING_HEAD_NUMBER_GAP_EM * size) {
        int outer = 0, clear = 0;
        float nearSize = 0.0f;
        int apart = kpl_edge_line_apart(context, baseline, size, inkTop, inkBottom, &outer, &clear, &nearSize);
        // The line's extent: its pieces (at most KPL_RUNNING_HEAD_PIECES here).
        float lineX0 = gutterStart, lineX1 = gutterEnd;
        for (size_t piece = 0; piece < pieces; piece++) {
            lineX0 = kpl_minf(lineX0, pieceX0[piece]);
            lineX1 = kpl_maxf(lineX1, pieceX1[piece]);
        }
        int numberBefore = kpl_line_is_page_number(lineFirst, lastLetter);
        // A line shaped as a chapter heading is never split; one that may be (number first, measure unknown) is split
        // only on the wider evidence of the outer band or of standing apart at a wide gap.
        int shape = kpl_chapter_heading_shape(context, lineX0, lineX1, gutterStart, gutterEnd, numberBefore, rtl, size);
        int heading = shape == 1;
        if (apart && outer && gap >= KPL_RUNNING_HEAD_GAP_EM * size && !heading) {
            return 1;  // a running head or foot in the margin: the body's lines next to it say nothing about it
        }
        if ((apart || clear) && !heading) {
            int number = numberBefore || kpl_rest_is_page_number(context, at, ch);
            // Neither character next to the gap bold (chapter headings often are, running heads rarely) nor larger
            // than the body.
            uint32_t boldFlags = KPL_CHAR_BOLD | KPL_CHAR_DRAWN_BOLD;
            float bodySize = kpl_maxf(context->bodySize, nearSize);
            int headLike = number && (lastLetter->flags & boldFlags) == 0 && (ch->flags & boldFlags) == 0
                && (!(bodySize > 0.0f) || size <= KPL_RUNNING_HEAD_MAX_SIZE * bodySize);
            if (headLike && ((apart && gap >= KPL_RUNNING_HEAD_GAP_EM * size)
                             || (clear && pieces <= KPL_RUNNING_HEAD_CLOSE_PIECES && shape == 0))) {
                return 1;  // a running head or foot with its page number
            }
        }
    }
    if (stitched > 0) {
        // Verse with a caesura, or columns drawn row by row: columns only where both facing edges are justified.
        size_t count = stitched + 1;
        float leftEdge = leftEdges[0], rightEdge = rightEdges[0];
        for (size_t row = 1; row < count; row++) {
            leftEdge = kpl_maxf(leftEdge, leftEdges[row]);
            rightEdge = kpl_minf(rightEdge, rightEdges[row]);
        }
        float tolerance = KPL_JUSTIFIED_EDGE_EM * size;
        size_t leftNear = kpl_count_near(leftEdges, count, leftEdge, tolerance);
        size_t rightNear = kpl_count_near(rightEdges, count, rightEdge, tolerance);
        int justified = leftNear >= 2 && rightNear >= 2 && 3 * leftNear >= 2 * count && 3 * rightNear >= 2 * count;
        crossed = crossed || !justified;
    }
    return !crossed && aligned;
}

/// Whether `ch` continues the line that ends with `previous`. `rtl` says the line is right-to-left text, which runs
/// leftward (Hebrew and Arabic come in logical order, so each letter lies left of the one before it), with digits
/// and embedded left-to-right words running rightward inside it. `lastLetter` is the open line's last non-space
/// character when `ch` is not a space (else NULL); `spaces` covers the whitespace glyphs drawn after it.
/// `lineFirst` is the open line's first character. `context` and `at` (`ch`'s stream index) are for telling a
/// column gutter from a wide gap inside a line.
static int kpl_continues_line(const KPLChar *lineFirst, const KPLChar *previous, const KPLChar *lastLetter,
                              const KPLSpaceCover *spaces, const KPLChar *ch, int breakHint, int rtl,
                              const KPLGutterContext *context, size_t at) {
    float size = kpl_maxf(previous->size, ch->size);
    if (!kpl_same_baseline(previous->baseline, previous->size, ch->baseline, ch->size)) {
        return 0;
    }
    // Left-to-right text moving backwards past the previous glyph's start means a new run (another line drawn over
    // the same baseline, or text placed out of order). Never glue it onto this line.
    if (!rtl && ch->box.x0 < previous->box.x0 - 0.2f * size) {
        return 0;
    }
    // A gap of more than KPL_WIDE_GAP_EM between two letters on one baseline may be a column gutter (two columns
    // whose lines share a baseline), whether PDFium hints a space or a line break there (it hints either across wide
    // gaps inside one line too). Never where whitespace glyphs the PDF drew show the line going on across it (a
    // stretched justified line, spaces typed to line text up: kpl_space_rules_out_gap), and only where the lines
    // around show a column (kpl_column_gutter). Measured from the last letter, as the left text may end with a drawn
    // space (word processors draw one at the end of a line) and PDFium may put a space of its own at the far side of
    // the gutter, and only where stream order is visual order: in left-to-right lines, and between two right-to-left
    // letters running leftward (at a change of direction the next character in logical order is not the visual
    // neighbour, so its distance says nothing), unless PDFium hints a line break and the gap is wider than 3 em.
    if (lastLetter != NULL) {
        float letterSize = kpl_maxf(lastLetter->size, ch->size);
        float gapStart = 0.0f, gapEnd = 0.0f;
        int wide = 0;
        if (!rtl) {
            gapStart = lastLetter->box.x1;
            gapEnd = ch->box.x0;
            wide = gapEnd - gapStart > KPL_WIDE_GAP_EM * letterSize;
        } else if (kpl_is_strong_rtl(lastLetter->code) && kpl_is_strong_rtl(ch->code)) {
            gapStart = ch->box.x1;
            gapEnd = lastLetter->box.x0;
            wide = gapEnd - gapStart > KPL_WIDE_GAP_EM * letterSize;
        }
        if (!wide && breakHint) {
            if (ch->box.x0 - lastLetter->box.x1 > lastLetter->box.x0 - ch->box.x1) {
                gapStart = lastLetter->box.x1;
                gapEnd = ch->box.x0;
            } else {
                gapStart = ch->box.x1;
                gapEnd = lastLetter->box.x0;
            }
            wide = gapEnd - gapStart > 3.0f * letterSize;
        }
        if (wide && lastLetter != previous) {
            wide = !kpl_space_rules_out_gap(spaces, gapStart, gapEnd, letterSize, context->chars, context->charCount,
                                            at);
        }
        if (wide && kpl_column_gutter(context, at, lineFirst, lastLetter, ch, rtl)) {
            return 0;
        }
    }
    return 1;
}

typedef struct {
    KPLChar *chars;
    size_t count;
    size_t capacity;
} KPLCharList;

static int kpl_char_list_push(KPLCharList *list, const KPLChar *ch) {
    if (!kpl_reserve((void **)&list->chars, &list->capacity, list->count + 1, sizeof(KPLChar))) {
        return 0;
    }
    list->chars[list->count++] = *ch;
    return 1;
}

static int kpl_char_list_insert(KPLCharList *list, size_t index, const KPLChar *ch) {
    if (!kpl_reserve((void **)&list->chars, &list->capacity, list->count + 1, sizeof(KPLChar))) {
        return 0;
    }
    memmove(&list->chars[index + 1], &list->chars[index], (list->count - index) * sizeof(KPLChar));
    list->chars[index] = *ch;
    list->count++;
    return 1;
}

/// How far back from the end of the open line a glyph drawn out of order may be put back (see
/// kpl_insertion_index). Real lines are far shorter; the bound keeps a pathological page (tens of thousands of
/// glyphs on one baseline, every other one drawn afterwards) linear instead of quadratic.
#define KPL_INSERTION_WINDOW 512u

static float kpl_centre_x(const KPLChar *ch) {
    return (ch->box.x0 + ch->box.x1) * 0.5f;
}

/// Where a character drawn out of stream order belongs in the open left-to-right line [start, list->count), whose
/// horizontal extent is [lineX0, lineX1]. Word processors draw a glyph that the main font lacks (an emoji, a
/// dingbat) with a fallback font after the rest of its line, back inside the line, in a gap left for it. Geometry
/// proves where it goes, so it joins the line there rather than starting a line of its own. Returns 1 and sets
/// `*index` when `ch` is on the line's baseline, inside its extent, within the last KPL_INSERTION_WINDOW characters,
/// and in a gap that holds it without covering a neighbouring glyph (a second copy of a glyph drawn over it, as fake
/// bold does, never fits); 0 otherwise.
static int kpl_insertion_index(const KPLCharList *list, size_t start, float lineX0, float lineX1, const KPLChar *ch,
                               size_t *index) {
    size_t count = list->count;
    if (count <= start) {
        return 0;
    }
    const KPLChar *last = &list->chars[count - 1];
    float size = kpl_maxf(last->size, ch->size);
    if (fabsf(ch->baseline - last->baseline) > 0.3f * size) {
        return 0;
    }
    float centre = kpl_centre_x(ch);
    if (!(centre > lineX0 && centre < lineX1)) {
        return 0;
    }
    size_t windowStart = start;
    if (count - start > KPL_INSERTION_WINDOW) {
        windowStart = count - KPL_INSERTION_WINDOW;
        if (kpl_centre_x(&list->chars[windowStart]) > centre) {
            return 0;  // its place is further back than the window reaches
        }
    }
    size_t at = windowStart;
    while (at < count && kpl_centre_x(&list->chars[at]) <= centre) {
        at++;
    }
    float allowed = 0.3f * kpl_maxf(ch->box.x1 - ch->box.x0, 0.1f * size);
    if (at > start) {
        const KPLChar *left = &list->chars[at - 1];
        if (!kpl_char_is_space(left) && left->box.x1 - ch->box.x0 > allowed) {
            return 0;
        }
    }
    if (at < count) {
        const KPLChar *right = &list->chars[at];
        if (!kpl_char_is_space(right) && ch->box.x1 - right->box.x0 > allowed) {
            return 0;
        }
    }
    *index = at;
    return 1;
}

typedef struct {
    KPLLine *lines;
    size_t count;
    size_t capacity;
} KPLLineList;

/// Scratch space for finishing lines, each array as long as the page's characters (plus one).
typedef struct {
    float *scratch;
    float *gaps;
    unsigned char *classes;
    KPLChar *spare;
} KPLLineWork;

static float kpl_median(float *values, size_t count) {
    if (count == 0) {
        return 0.0f;
    }
    qsort(values, count, sizeof(float), kpl_compare_float);
    return values[count / 2];
}

enum { KPL_DIR_SPACE = 0, KPL_DIR_LTR = 1, KPL_DIR_RTL = 2, KPL_DIR_NEUTRAL = 3 };

/// Whether a character takes no direction of its own (punctuation, symbols, emoji): neither a strong letter of
/// either direction nor a digit.
static int kpl_is_neutral_code(uint32_t code) {
    return !kpl_is_strong_rtl(code) && !kpl_is_strong_ltr(code) && !kpl_is_digit(code);
}

/// The widest empty stretch of [low, high] that no glyph of chars[wordStart..wordEnd) outside chars[skipStart..skipEnd)
/// covers: what a reader sees between two runs of a word when a third run's glyph (a hyphen PDFium hands back after
/// the digits it stands before, "ב-1990") is drawn between them. Words longer than 64 characters are not looked into.
static float kpl_free_stretch(const KPLChar *chars, size_t wordStart, size_t wordEnd, size_t skipStart,
                              size_t skipEnd, float low, float high) {
    if (high <= low || wordEnd - wordStart > 64) {
        return high - low;
    }
    float starts[64];
    float ends[64];
    size_t count = 0;
    for (size_t at = wordStart; at < wordEnd; at++) {
        if (at >= skipStart && at < skipEnd) {
            continue;
        }
        float x0 = kpl_maxf(kpl_advance_x0(&chars[at]), low);
        float x1 = kpl_minf(kpl_advance_x1(&chars[at]), high);
        if (x1 <= x0) {
            continue;
        }
        size_t slot = count++;
        while (slot > 0 && starts[slot - 1] > x0) {
            starts[slot] = starts[slot - 1];
            ends[slot] = ends[slot - 1];
            slot--;
        }
        starts[slot] = x0;
        ends[slot] = x1;
    }
    float widest = 0.0f;
    float reached = low;
    for (size_t at = 0; at < count; at++) {
        widest = kpl_maxf(widest, starts[at] - reached);
        reached = kpl_maxf(reached, ends[at]);
    }
    return kpl_maxf(widest, high - reached);
}

/// The empty space between each pair of neighbouring characters of one line: `gaps[i]` is the gap between
/// chars[i - 1] and chars[i] (only meaningful when neither is whitespace). Inside a run of one direction it is the
/// distance between the two glyphs. Where a word changes direction ("abc" then a Hebrew word then "def", or a
/// Hebrew letter followed by digits), logically neighbouring characters are not visual neighbours (logical order
/// jumps to the far end of the other run), so the gap there is measured between the two runs' extents: the
/// distance a reader sees between them, less any glyph of the word drawn between them (kpl_free_stretch).
static void kpl_line_gaps(const KPLChar *chars, size_t count, float *gaps, unsigned char *classes) {
    for (size_t index = 0; index < count; index++) {
        uint32_t code = chars[index].code;
        gaps[index] = 0.0f;
        if (kpl_char_is_space(&chars[index])) {
            classes[index] = KPL_DIR_SPACE;
        } else if (kpl_is_strong_rtl(code)) {
            classes[index] = KPL_DIR_RTL;
        } else if (kpl_is_strong_ltr(code) || kpl_is_digit(code)) {
            classes[index] = KPL_DIR_LTR;
        } else {
            classes[index] = KPL_DIR_NEUTRAL;
        }
    }
    size_t index = 0;
    while (index < count) {
        if (classes[index] == KPL_DIR_SPACE) {
            index++;
            continue;
        }
        size_t wordStart = index;
        while (index < count && classes[index] != KPL_DIR_SPACE) {
            index++;
        }
        size_t wordEnd = index;
        // Neutral characters (punctuation, symbols, emoji) belong to the run before them in the word, or, at the
        // word's start, to the run after them.
        unsigned char firstStrong = KPL_DIR_LTR;
        for (size_t at = wordStart; at < wordEnd; at++) {
            if (classes[at] != KPL_DIR_NEUTRAL) {
                firstStrong = classes[at];
                break;
            }
        }
        unsigned char current = firstStrong;
        for (size_t at = wordStart; at < wordEnd; at++) {
            if (classes[at] == KPL_DIR_NEUTRAL) {
                classes[at] = current;
            } else {
                current = classes[at];
            }
        }
        // Runs of one direction, and the gaps inside and between them. Neutral characters make runs of their own,
        // since a writer may draw them in either order beside a right-to-left word ("..." after a Hebrew word,
        // drawn left to right at its left end): only their run's extent says how far they stand from it.
        float previousMin = 0.0f;
        float previousMax = 0.0f;
        size_t previousStart = wordStart;
        size_t at = wordStart;
        while (at < wordEnd) {
            size_t runStart = at;
            unsigned char direction = classes[at];
            int neutral = kpl_is_neutral_code(chars[at].code);
            float runMin = kpl_advance_x0(&chars[at]);
            float runMax = kpl_advance_x1(&chars[at]);
            at++;
            while (at < wordEnd && classes[at] == direction && kpl_is_neutral_code(chars[at].code) == neutral) {
                gaps[at] = kpl_char_gap(&chars[at - 1], &chars[at]);
                runMin = kpl_minf(runMin, kpl_advance_x0(&chars[at]));
                runMax = kpl_maxf(runMax, kpl_advance_x1(&chars[at]));
                at++;
            }
            if (runStart > wordStart) {
                float previousCentre = (previousMin + previousMax) * 0.5f;
                float centre = (runMin + runMax) * 0.5f;
                float low = centre >= previousCentre ? previousMax : runMax;
                float high = centre >= previousCentre ? runMin : previousMin;
                gaps[runStart] = high <= low ? high - low
                                             : kpl_free_stretch(chars, wordStart, wordEnd, previousStart, at, low, high);
            }
            previousMin = runMin;
            previousMax = runMax;
            previousStart = runStart;
        }
    }
}

/// Whether a word space goes between two neighbouring non-space characters of one line, `gap` apart (see
/// kpl_line_gaps). `letterSpacing` is the line's typical gap between letters (0 unless the line is letter-spaced),
/// so a letter-spaced word does not come out as "T h e".
static int kpl_needs_space(const KPLChar *previous, const KPLChar *ch, float gap, float letterSpacing) {
    if (kpl_is_unspaced_cjk(previous->code) && kpl_is_unspaced_cjk(ch->code)) {
        return 0;  // Chinese and Japanese put no spaces between words
    }
    float size = kpl_maxf(previous->size, ch->size);
    gap -= letterSpacing;
    if (((previous->flags | ch->flags) & KPL_HINT_INSERTED) != 0) {
        // A glyph placed into its gap: the gap is the space the word processor left around it.
        return gap > 0.15f * size;
    }
    int spaceHint = (ch->flags & KPL_HINT_SPACE) != 0;
    int breakHint = (ch->flags & KPL_HINT_BREAK) != 0;
    // PDFium's space hint is believed unless the letters overlap; on a letter-spaced line PDFium hints a space
    // between every pair of letters, so there it also needs a gap wider than the letter spacing.
    int hintHolds = spaceHint && gap > -0.2f * size && (letterSpacing <= 0.0f || gap > 0.1f * size);
    return hintHolds || (breakHint && gap > 0.1f * size) || gap > 0.3f * size;
}

/// The line's letter spacing: the median gap between neighbouring non-space letters when it is clearly positive
/// (text set with extra tracking), else 0. Six or more gaps say it by their median; a short heading ("THE END",
/// "Act II", "ONE") says it with as few as two gaps when they are all clearly positive and equal, as tracking makes
/// them (word gaps between letters drawn without space glyphs vary with the words). Capped at half an em, so a line
/// of one-letter words cannot pass its word gaps off as letter spacing.
static float kpl_letter_spacing(const KPLChar *chars, const float *gaps, size_t count, float lineSize,
                                float *scratch) {
    size_t gapCount = 0;
    for (size_t index = 1; index < count; index++) {
        const KPLChar *previous = &chars[index - 1];
        const KPLChar *ch = &chars[index];
        if (kpl_char_is_space(previous) || kpl_char_is_space(ch)
            || ((previous->flags | ch->flags) & KPL_HINT_INSERTED) != 0
            || kpl_is_unspaced_cjk(previous->code) || kpl_is_unspaced_cjk(ch->code)) {
            continue;  // CJK ink gaps and placed glyphs say nothing about tracking
        }
        scratch[gapCount++] = gaps[index];
    }
    if (gapCount < 2 || !(lineSize > 0.0f)) {
        return 0.0f;
    }
    float median = kpl_median(scratch, gapCount);  // sorts scratch
    if (gapCount < 6) {
        float spread = scratch[gapCount - 1] - scratch[0];
        if (!(scratch[0] > 0.1f * lineSize) || spread > 0.12f * lineSize) {
            return 0.0f;
        }
    }
    if (median <= 0.05f * lineSize) {
        return 0.0f;
    }
    return kpl_minf(median, 0.5f * lineSize);
}

/// The other half of a bracket or quotation mark that right-to-left text draws mirrored, or 0.
static uint32_t kpl_mirrored_pair(uint32_t code) {
    switch (code) {
        case '(': return ')';
        case ')': return '(';
        case '[': return ']';
        case ']': return '[';
        case '{': return '}';
        case '}': return '{';
        case '<': return '>';
        case '>': return '<';
        case 0x00AB: return 0x00BB;  // guillemets
        case 0x00BB: return 0x00AB;
        case 0x2039: return 0x203A;  // single guillemets
        case 0x203A: return 0x2039;
        default: return 0;
    }
}

/// Which way a bracket pairs: 1 opening, -1 closing, 0 not a bracket; kind says which pair (0 to 5).
static int kpl_bracket_side(uint32_t code, int *kind) {
    static const uint32_t opening[] = {'(', '[', '{', 0x00AB, 0x2039, '<'};
    static const uint32_t closing[] = {')', ']', '}', 0x00BB, 0x203A, '>'};
    for (int index = 0; index < 6; index++) {
        if (code == opening[index] || code == closing[index]) {
            *kind = index;
            return code == opening[index] ? 1 : -1;
        }
    }
    return 0;
}

/// Whether the brackets of lines[first..last] pair up when read as given (swapped 0) or each swapped for its pair
/// (swapped 1): no kind closes before it opens, and none is left open. *found counts the brackets.
static int kpl_brackets_pair_up(const KPLPage *page, size_t first, size_t last, int swapped, size_t *found) {
    int depth[6] = {0, 0, 0, 0, 0, 0};
    int ok = 1;
    *found = 0;
    for (size_t at = first; at <= last; at++) {
        const KPLLine *line = &page->lines[at];
        for (size_t index = 0; index < line->charCount; index++) {
            int kind = 0;
            int side = kpl_bracket_side(page->chars[line->firstChar + index].code, &kind);
            if (side == 0) {
                continue;
            }
            (*found)++;
            depth[kind] += swapped ? -side : side;
            ok = ok && depth[kind] >= 0;
        }
    }
    for (int kind = 0; kind < 6; kind++) {
        ok = ok && depth[kind] == 0;
    }
    return ok;
}

/// Whether lines[index] reads straight on from lines[index - 1] in one column: right to left, the next baseline down
/// within 3.5 times the larger line size (double spacing in a tall face), and the two lines overlapping across the
/// page.
static int kpl_bracket_line_follows(const KPLPage *page, size_t index) {
    const KPLLine *above = &page->lines[index - 1];
    const KPLLine *line = &page->lines[index];
    float size = above->maxSize > line->maxSize ? above->maxSize : line->maxSize;
    float step = line->baseline - above->baseline;
    return line->rtl && step > 0.3f * size && step <= 3.5f * size
        && line->box.x0 < above->box.x1 && above->box.x0 < line->box.x1;
}

/// Whether lines[index], read as given (swapped 0) or swapped, leaves brackets open for the lines after it to close,
/// and only such: no bracket closes there that the line did not open (counted per kind, as kpl_brackets_pair_up
/// counts them, so "([)]" crosses but pairs), and the last bracket it leaves open stands after the line's first word
/// ("(… [x] …" leaves its parenthesis open, and so does "(… «x" with both; a list mark alone at the line's start,
/// "1)" or "(א", is no such bracket).
static int kpl_bracket_left_open(const KPLPage *page, size_t index, int swapped) {
    const KPLLine *line = &page->lines[index];
    size_t openAt[6][16];  // the offsets of the brackets of each kind still open
    size_t open[6] = {0, 0, 0, 0, 0, 0};
    size_t firstSpace = SIZE_MAX;
    for (size_t offset = 0; offset < line->charCount; offset++) {
        uint32_t code = page->chars[line->firstChar + offset].code;
        int kind = 0;
        int side = kpl_bracket_side(code, &kind);
        side = swapped ? -side : side;
        if (side == 1) {
            if (open[kind] == 16) {
                return 0;
            }
            openAt[kind][open[kind]++] = offset;
        } else if (side == -1) {
            if (open[kind] == 0) {
                return 0;
            }
            open[kind]--;
        }
        if (firstSpace == SIZE_MAX && kpl_is_whitespace(code)) {
            firstSpace = offset;
        }
    }
    size_t last = 0;
    int any = 0;
    for (int kind = 0; kind < 6; kind++) {
        if (open[kind] > 0) {
            size_t at = openAt[kind][open[kind] - 1];
            last = !any || at > last ? at : last;
            any = 1;
        }
    }
    return any && firstSpace != SIZE_MAX && last > firstSpace;
}

/// Whether the lines lines[first..last] are set at one line step, with no wider step, such as the space between two
/// paragraphs, inside them: no step between them is wider than the narrowest step among them and the steps to the
/// lines just above and below (where those follow on, kpl_bracket_line_follows) by more than a tenth and half a point.
static int kpl_bracket_run_even(const KPLPage *page, size_t first, size_t last) {
    float narrowest = INFINITY;
    float widest = 0.0f;
    for (size_t index = first + 1; index <= last; index++) {
        float step = page->lines[index].baseline - page->lines[index - 1].baseline;
        narrowest = fminf(narrowest, step);
        widest = fmaxf(widest, step);
    }
    if (first > 0 && kpl_bracket_line_follows(page, first)) {
        narrowest = fminf(narrowest, page->lines[first].baseline - page->lines[first - 1].baseline);
    }
    if (last + 1 < page->lineCount && kpl_bracket_line_follows(page, last + 1)) {
        narrowest = fminf(narrowest, page->lines[last + 1].baseline - page->lines[last].baseline);
    }
    return widest <= narrowest * 1.1f + 0.5f;
}

/// The run of right-to-left lines from lines[first] whose brackets settle how they read: the line alone when its
/// brackets pair up only as given or only swapped; or, when they pair up neither way, with the lines that follow
/// straight on in one column (kpl_bracket_line_follows; up to three more) up to the first that makes them pair up one
/// way only, as when a bracket opens on one line and closes on the next (a line between may close one and open
/// another). Such a run counts only when, read that way, the first line leaves brackets open for the lines after it
/// (kpl_bracket_left_open), so a list mark's lone bracket ("1)" at a line's start) is never paired with another
/// line's, and when its lines are set at one step (kpl_bracket_run_even), so it does not reach across the space
/// between two paragraphs. Returns 1 for read as given, 2 for swapped, 0 for none (no brackets, or no such run), and
/// sets *last.
static int kpl_bracket_run(const KPLPage *page, size_t first, size_t *last) {
    *last = first;
    size_t found = 0;
    if (!page->lines[first].rtl) {
        return 0;
    }
    for (size_t end = first; end < page->lineCount && end <= first + 3; end++) {
        if (end > first && !kpl_bracket_line_follows(page, end)) {
            return 0;
        }
        int given = kpl_brackets_pair_up(page, first, end, 0, &found);
        if (found == 0 && end == first) {
            return 0;
        }
        int drawn = kpl_brackets_pair_up(page, first, end, 1, &found);
        if (given != drawn) {
            if (end > first
                && (!kpl_bracket_left_open(page, first, drawn) || !kpl_bracket_run_even(page, first, end))) {
                return 0;
            }
            *last = end;
            return given ? 1 : 2;
        }
    }
    return 0;
}

/// PDFium returns a right-to-left line's brackets either as meant (most writers map the drawn glyph back) or as the
/// glyph drawn, which a right-to-left run mirrors (LibreOffice): "(" opening a word reads as ")". A line, or a run
/// of lines that a bracket pair spans (kpl_bracket_run), shows which when its brackets pair up only as given or
/// only once each is swapped for its pair. The page goes by those runs' votes; with no vote, or as many that read
/// right as given, every bracket keeps its code. On a page drawn that way, only a run whose brackets pair up once
/// swapped is swapped, whole. Where a line mixes runs (a bracket beside a Latin word or a number can be drawn in a
/// left-to-right run and keep its glyph) or has a bracket that pairs with nothing ("1)", "3 < 5"), its brackets
/// keep their codes: a writer that maps glyphs back to text once for the whole document leaves no way to tell which
/// a code was.
static void kpl_mirror_page_brackets(KPLPage *page) {
    size_t asGiven = 0;
    size_t asDrawn = 0;
    size_t last = 0;
    for (size_t index = 0; index < page->lineCount; index = last + 1) {
        int reads = kpl_bracket_run(page, index, &last);
        asGiven += reads == 1;
        asDrawn += reads == 2;
    }
    if (asDrawn <= asGiven) {
        return;
    }
    for (size_t index = 0; index < page->lineCount; index = last + 1) {
        if (kpl_bracket_run(page, index, &last) != 2) {
            continue;
        }
        for (size_t at = index; at <= last; at++) {
            const KPLLine *line = &page->lines[at];
            for (size_t offset = 0; offset < line->charCount; offset++) {
                KPLChar *ch = &page->chars[line->firstChar + offset];
                uint32_t pair = kpl_mirrored_pair(ch->code);
                ch->code = pair != 0 ? pair : ch->code;
            }
        }
    }
}

/// Closes the line made of chars [start, list->count): trims whitespace at both ends of a line that has other
/// characters, puts word spaces where the gaps between letters call for them, then measures the line.
static int kpl_finish_line(KPLCharList *list, size_t start, KPLLineList *lines, const KPLLineWork *work) {
    float *scratch = work->scratch;
    KPLChar *spare = work->spare;
    size_t end = list->count;
    if (end <= start) {
        return 1;
    }
    size_t first = start;
    while (first < end && kpl_char_is_space(&list->chars[first])) {
        first++;
    }
    int whitespaceOnly = (first == end);
    int spaceBefore = 0;
    int spaceAfter = 0;
    if (!whitespaceOnly) {
        size_t last = end;
        while (last > first && kpl_char_is_space(&list->chars[last - 1])) {
            last--;
        }
        uint32_t firstFlags = list->chars[first].flags;
        spaceBefore = first > start
            || ((firstFlags & KPL_HINT_SPACE) != 0 && (firstFlags & KPL_HINT_BREAK) == 0);
        spaceAfter = last < end;
        if (first > start) {
            memmove(&list->chars[start], &list->chars[first], (last - first) * sizeof(KPLChar));
        }
        list->count = start + (last - first);
        end = list->count;
    }

    // Word spaces, decided for the whole line at once so they can depend on its letter spacing.
    size_t sizeCount = 0;
    for (size_t index = start; index < end; index++) {
        if (whitespaceOnly || !kpl_char_is_space(&list->chars[index])) {
            scratch[sizeCount++] = list->chars[index].size;
        }
    }
    float medianSize = kpl_median(scratch, sizeCount);
    size_t length = end - start;
    memcpy(spare, &list->chars[start], length * sizeof(KPLChar));
    kpl_line_gaps(spare, length, work->gaps, work->classes);
    float letterSpacing = whitespaceOnly ? 0.0f
                                         : kpl_letter_spacing(spare, work->gaps, length, medianSize, scratch);
    if (!kpl_reserve((void **)&list->chars, &list->capacity, start + 2 * length, sizeof(KPLChar))) {
        return 0;
    }
    list->count = start;
    for (size_t index = 0; index < length; index++) {
        KPLChar ch = spare[index];
        if (index > 0 && !kpl_char_is_space(&spare[index - 1]) && !kpl_char_is_space(&ch)
            && kpl_needs_space(&spare[index - 1], &ch, work->gaps[index], letterSpacing)) {
            const KPLChar *previous = &spare[index - 1];
            KPLChar space = *previous;
            space.code = ' ';
            space.flags = KPL_CHAR_GENERATED
                | (previous->flags & ch.flags & (KPL_CHAR_ITALIC | KPL_CHAR_BOLD | KPL_CHAR_DRAWN_BOLD));
            if ((ch.box.x0 + ch.box.x1) >= (previous->box.x0 + previous->box.x1)) {
                space.box.x0 = previous->box.x1;
                space.box.x1 = kpl_maxf(previous->box.x1, ch.box.x0);
            } else {
                space.box.x0 = kpl_minf(ch.box.x1, previous->box.x0);
                space.box.x1 = previous->box.x0;
            }
            space.advanceX0 = space.box.x0;
            space.advanceX1 = space.box.x1;
            list->chars[list->count++] = space;
        }
        ch.flags &= ~(KPL_HINTS | KPL_EDGE_MARKS);
        list->chars[list->count++] = ch;
    }
    end = list->count;
    if (!whitespaceOnly && end > start) {
        list->chars[start].flags |= spaceBefore ? KPL_EDGE_SPACE_BEFORE : 0u;
        list->chars[end - 1].flags |= spaceAfter ? KPL_EDGE_SPACE_AFTER : 0u;
    }

    KPLLine line;
    memset(&line, 0, sizeof(line));
    line.firstChar = start;
    line.charCount = end - start;
    line.whitespaceOnly = whitespaceOnly;

    sizeCount = 0;
    int haveBox = 0;
    size_t rtlCount = 0;
    size_t ltrCount = 0;
    for (size_t index = start; index < end; index++) {
        const KPLChar *ch = &list->chars[index];
        if (!whitespaceOnly && kpl_char_is_space(ch)) {
            continue;
        }
        scratch[sizeCount++] = ch->size;
        line.maxSize = kpl_maxf(line.maxSize, ch->size);
        rtlCount += kpl_is_strong_rtl(ch->code) ? 1 : 0;
        ltrCount += kpl_is_strong_ltr(ch->code) ? 1 : 0;
        if (!haveBox) {
            line.box = ch->box;
            haveBox = 1;
        } else {
            line.box.x0 = kpl_minf(line.box.x0, ch->box.x0);
            line.box.y0 = kpl_minf(line.box.y0, ch->box.y0);
            line.box.x1 = kpl_maxf(line.box.x1, ch->box.x1);
            line.box.y1 = kpl_maxf(line.box.y1, ch->box.y1);
        }
    }
    line.size = kpl_median(scratch, sizeCount);
    // The largest size, capped at 1.5 times the median so one stray glyph (an outsized emoji, a bad matrix) cannot
    // stand for the whole line; small capitals are 0.7 to 0.8 of the full size, well inside the cap.
    line.maxSize = kpl_minf(line.maxSize, 1.5f * line.size);
    line.rtl = rtlCount > ltrCount;

    // Baseline: median over full-size characters, so a superscript cannot move it.
    size_t baselineCount = 0;
    for (size_t index = start; index < end; index++) {
        const KPLChar *ch = &list->chars[index];
        if (!whitespaceOnly && kpl_char_is_space(ch)) {
            continue;
        }
        if (ch->size >= 0.85f * line.size) {
            scratch[baselineCount++] = ch->baseline;
        }
    }
    line.baseline = baselineCount > 0 ? kpl_median(scratch, baselineCount) : list->chars[start].baseline;

    if (!kpl_reserve((void **)&lines->lines, &lines->capacity, lines->count + 1, sizeof(KPLLine))) {
        return 0;
    }
    lines->lines[lines->count++] = line;
    return 1;
}

/// How much larger than the text after it a line's one or two opening glyphs must be to count as a drop cap that
/// ends its own line (kpl_build_lines), as kpl_join_drop_caps takes it. A superscript is usually about 0.58 times the
/// size of its text, under 1.8 times smaller.
#define KPL_DROP_CAP_LINE_RATIO 1.8f

/// How many times kpl_build_lines looks for the text beside a possible drop cap on one page (each look reads every
/// character): enough for any real page, while a page of thousands of large and small glyphs in turn stays linear.
#define KPL_DROP_CAP_LOOKS 64

/// A capital letter with a mark above it (an accent, a ring, a dot): a drop cap's size is set so its ink, mark and
/// all, fills the lines beside it, so the letter itself stands lower than a plain capital of the same size would.
static int kpl_is_capital_with_mark_above(uint32_t code) {
    if (code >= 0x00C0 && code <= 0x00DD) {
        return code != 0x00C6 && code != 0x00C7 && code != 0x00D0 && code != 0x00D7 && code != 0x00D8;
    }
    if (code >= 0x0100 && code <= 0x017F) {  // Latin Extended-A pairs capitals with small letters
        int capitalEven = (code <= 0x0137) || (code >= 0x014A && code <= 0x0177);
        return code == 0x0178 || (capitalEven ? code % 2 == 0 : code % 2 == 1);
    }
    return (code >= 0x0386 && code <= 0x038F) || code == 0x0401 || code == 0x0407 || code == 0x0419;
}

/// Where the ink of a capital set at `size` on `baseline` starts: about 0.7 of its size up for a plain capital, 0.85
/// for one with a mark above it (kpl_is_capital_with_mark_above), whose size was chosen to fit the mark too.
static float kpl_cap_ink_top(uint32_t code, float baseline, float size) {
    return baseline - (kpl_is_capital_with_mark_above(code) ? 0.85f : 0.7f) * size;
}

/// A character kpl_text_beside_cap weighs: drawn, upright, not whitespace or a line break, with a size and position.
static int kpl_cap_neighbour(const KPLChar *ch) {
    return (ch->flags & (KPL_CHAR_GENERATED | KPL_CHAR_ROTATED)) == 0 && !kpl_is_line_break_code(ch->code)
        && !kpl_char_is_space(ch) && ch->size > 0.0f && kpl_finite(ch->baseline) && kpl_finite(ch->box.x0)
        && kpl_finite(ch->box.x1);
}

/// Whether text stands beside a glyph set at `capSize` on `capBaseline`, as beside a drop cap: some smaller
/// character (at least KPL_DROP_CAP_LINE_RATIO times smaller) whose baseline lies within the glyph's capital
/// height, at least about a line above its baseline, starting just right of the glyph, with nothing on its baseline
/// to its left over the glyph (so it starts a line there, rather than running on above the glyph). A large word or
/// chapter number in a heading, a letter after a superscript, or a large word mid-paragraph has no such text.
static int kpl_text_beside_cap(const KPLPage *page, KPLRect capBox, uint32_t capCode, float capBaseline,
                               float capSize) {
    float capInkTop = kpl_cap_ink_top(capCode, capBaseline, capSize);
    int tried = 0;  // characters checked for text running on to their left: a few starts are enough to find one
    for (size_t index = 0; index < page->charCount && tried < 16; index++) {
        const KPLChar *ch = &page->chars[index];
        if (!kpl_cap_neighbour(ch) || capSize < KPL_DROP_CAP_LINE_RATIO * ch->size) {
            continue;
        }
        if (!(ch->baseline >= capInkTop + 0.3f * ch->size && ch->baseline <= capBaseline - 0.9f * ch->size
              && ch->box.x0 >= capBox.x1 - 0.3f * ch->size && ch->box.x0 <= capBox.x1 + 2.5f * ch->size)) {
            continue;
        }
        tried++;
        int runsOn = 0;
        for (size_t other = 0; other < page->charCount && !runsOn; other++) {
            const KPLChar *left = &page->chars[other];
            runsOn = other != index && kpl_cap_neighbour(left)
                && fabsf(left->baseline - ch->baseline) <= 0.3f * ch->size
                && left->box.x1 > capBox.x0 && left->box.x0 < ch->box.x0 - 0.1f * ch->size;
        }
        if (!runsOn) {
            return 1;
        }
    }
    return 0;
}

static KPLError kpl_build_lines(KPLPage *page) {
    KPLCharList out = { NULL, 0, 0 };
    KPLLineList lines = { NULL, 0, 0 };
    size_t room = page->charCount + 1;
    KPLLineWork work;
    work.scratch = kpl_malloc(room * sizeof(float));
    work.gaps = kpl_malloc(room * sizeof(float));
    work.classes = kpl_malloc(room);
    work.spare = kpl_malloc(room * sizeof(KPLChar));
    // aheadRtl[i]: the first letter of a strong direction at or after character i, before the next line break,
    // is right-to-left. A right-to-left line may open with a dash, digits or a Latin word ("- " before a line of
    // dialogue, "12" before an Arabic sentence); its direction is that of the letters that follow.
    unsigned char *aheadRtl = kpl_malloc(room);
    KPLGutterContext gutters = { { NULL, 0 }, page->chars, page->charCount, page->pageBox, 0.0f, 0.0f, 0.0f };
    int ok = work.scratch != NULL && work.gaps != NULL && work.classes != NULL && work.spare != NULL
        && aheadRtl != NULL;
    ok = ok && kpl_build_run_index(page, &gutters.runs);
    ok = ok && kpl_body_metrics(&gutters);
    // Room for every input char plus one inserted space per input char.
    ok = ok && kpl_reserve((void **)&out.chars, &out.capacity, page->charCount * 2 + 1, sizeof(KPLChar));
    if (!ok) {
        free(work.scratch);
        free(work.gaps);
        free(work.classes);
        free(work.spare);
        free(aheadRtl);
        free(gutters.runs.runs);
        free(out.chars);
        return KPL_ERR_MEMORY;
    }
    unsigned char nextStrong = 0;  // 0 none, 1 left to right, 2 right to left
    for (size_t index = page->charCount; index > 0; index--) {
        const KPLChar *ch = &page->chars[index - 1];
        if (kpl_is_line_break_code(ch->code)) {
            nextStrong = 0;
        } else if ((ch->flags & (KPL_CHAR_GENERATED | KPL_CHAR_ROTATED)) == 0) {
            if (kpl_is_strong_rtl(ch->code)) {
                nextStrong = 2;
            } else if (kpl_is_strong_ltr(ch->code)) {
                nextStrong = 1;
            }
        }
        aheadRtl[index - 1] = nextStrong == 2;
    }

    size_t lineStart = 0;
    int lineRtl = 0;     // the open line holds a right-to-left letter
    float lineX0 = 0.0f; // horizontal extent of the open line
    float lineX1 = 0.0f;
    int breakHint = 0;
    int spaceHint = 0;
    KPLSpaceCover trailingSpaces = { 0, 0, 0, 0, 0 };  // whitespace glyphs at the open line's end, as PDFium drew them
    int capLooks = 0;  // kpl_text_beside_cap calls so far (KPL_DROP_CAP_LOOKS)
    size_t capScan = 0;  // the open line's first non-space character, or a space at or before it (see below)
    for (size_t index = 0; index < page->charCount && ok; index++) {
        KPLChar ch = page->chars[index];
        int generated = (ch.flags & KPL_CHAR_GENERATED) != 0;
        if (kpl_is_line_break_code(ch.code)) {
            breakHint = 1;  // PDFium's (or the PDF's) line break: a hint, checked against geometry below
            continue;
        }
        if (generated) {
            if (ch.code == ' ' || ch.code == 0x00A0) {
                spaceHint = 1;
            }
            continue;  // generated characters never enter the text themselves
        }
        if ((ch.flags & KPL_CHAR_ROTATED) != 0) {
            // Sideways or diagonal text read in another frame, or left out (see kpl_load_page_into). Its boxes are
            // in another direction, so here it would only shatter into one-letter lines.
            continue;
        }
        if (ch.code == 0) {
            ch.code = 0xFFFD;
        }
        ch.flags &= ~KPL_HINTS;
        const KPLChar *previous = out.count > lineStart ? &out.chars[out.count - 1] : NULL;
        kpl_sanitize_char(&ch, previous != NULL ? previous : (out.count > 0 ? &out.chars[out.count - 1] : NULL));
        int rtl = lineRtl || kpl_is_strong_rtl(ch.code) || aheadRtl[index];

        const KPLChar *lastLetter = NULL;
        if (previous != NULL && !kpl_char_is_space(&ch)) {
            // Only the spaces right before a letter are stepped over, so this stays linear.
            for (size_t back = out.count; back > lineStart; back--) {
                if (!kpl_char_is_space(&out.chars[back - 1])) {
                    lastLetter = &out.chars[back - 1];
                    break;
                }
            }
        }
        // A drop cap (one or two glyphs, set at least KPL_DROP_CAP_LINE_RATIO times the size of the text that follows)
        // ends its line here, though its baseline may sit within reach of a body line further down: on its own it is
        // joined to its paragraph by kpl_join_drop_caps; left in this line it would land inside another line.
        // Only a glyph with text beside it, above its baseline, counts (kpl_text_beside_cap).
        int capAlone = 0;
        if (previous != NULL && !kpl_char_is_space(&ch) && ch.size > 0.0f) {
            size_t glyphs = 0;
            int large = 1;
            KPLRect capBox = out.chars[lineStart].box;
            // Leading spaces count for nothing here, so they are stepped over once per line, not once per character
            // (a line of thousands of spaces would otherwise cost their number times the line's length).
            capScan = capScan < lineStart ? lineStart : capScan;
            while (capScan < out.count && kpl_char_is_space(&out.chars[capScan])) {
                capScan++;
            }
            for (size_t back = capScan; back < out.count && large && glyphs <= 2; back++) {
                const KPLChar *capChar = &out.chars[back];
                if (!kpl_char_is_space(capChar)) {
                    glyphs++;
                    large = capChar->size >= KPL_DROP_CAP_LINE_RATIO * ch.size;
                    capBox.x0 = kpl_minf(capBox.x0, capChar->box.x0);
                    capBox.x1 = kpl_maxf(capBox.x1, capChar->box.x1);
                }
            }
            if (large && glyphs >= 1 && glyphs <= 2 && capLooks < KPL_DROP_CAP_LOOKS) {
                capLooks++;
                const KPLChar *capFirst = &out.chars[capScan];
                capAlone = kpl_text_beside_cap(page, capBox, out.chars[capScan].code, capFirst->baseline,
                                               capFirst->size);
            }
        }
        // Likewise a glyph that size arriving after smaller text on its baseline (a drop cap drawn after the line it
        // stands beside, or after the previous paragraph's last line) starts a line of its own.
        if (!capAlone && previous != NULL && lastLetter != NULL && lastLetter->size > 0.0f
            && ch.size >= KPL_DROP_CAP_LINE_RATIO * lastLetter->size
            && (kpl_is_strong_ltr(ch.code) || kpl_is_digit(ch.code))
            && capLooks < KPL_DROP_CAP_LOOKS) {
            capLooks++;
            capAlone = kpl_text_beside_cap(page, ch.box, ch.code, ch.baseline, ch.size);
        }
        if (previous != NULL
            && (capAlone
                || !kpl_continues_line(&out.chars[lineStart], previous, lastLetter, &trailingSpaces, &ch, breakHint,
                                       rtl, &gutters, index))) {
            size_t at = 0;
            if (!rtl && !capAlone && kpl_insertion_index(&out, lineStart, lineX0, lineX1, &ch, &at)) {
                ch.flags |= KPL_HINT_INSERTED;
                capScan = lineStart;  // the insertion may land among the leading spaces
                ok = kpl_char_list_insert(&out, at, &ch);
                breakHint = 0;
                spaceHint = 0;
                continue;
            }
            ok = kpl_finish_line(&out, lineStart, &lines, &work);
            lineStart = out.count;
            capScan = lineStart;  // trimming may have moved the line's end back past the old scan
            lineRtl = 0;
            previous = NULL;
            kpl_space_cover_reset(&trailingSpaces);
        }
        if (spaceHint) {
            ch.flags |= KPL_HINT_SPACE;
        }
        if (breakHint) {
            ch.flags |= KPL_HINT_BREAK;
        }
        if (kpl_is_strong_rtl(ch.code)) {
            lineRtl = 1;
        }
        if (previous == NULL) {
            lineX0 = ch.box.x0;
            lineX1 = ch.box.x1;
        } else {
            lineX0 = kpl_minf(lineX0, ch.box.x0);
            lineX1 = kpl_maxf(lineX1, ch.box.x1);
        }
        if (kpl_char_is_space(&ch)) {
            kpl_space_cover_add(&trailingSpaces, &page->chars[index]);
        } else {
            kpl_space_cover_reset(&trailingSpaces);
        }
        ok = ok && kpl_char_list_push(&out, &ch);
        breakHint = 0;
        spaceHint = 0;
    }
    if (ok) {
        ok = kpl_finish_line(&out, lineStart, &lines, &work);
    }
    free(work.scratch);
    free(work.gaps);
    free(work.classes);
    free(work.spare);
    free(aheadRtl);
    free(gutters.runs.runs);
    if (!ok) {
        free(out.chars);
        free(lines.lines);
        return KPL_ERR_MEMORY;
    }
    free(page->chars);
    page->chars = out.chars;
    page->charCount = out.count;
    free(page->lines);
    page->lines = lines.lines;
    page->lineCount = lines.count;
    kpl_mirror_page_brackets(page);
    return KPL_OK;
}

// MARK: - Layout: line pitch

static int kpl_lines_overlap_horizontally(const KPLLine *a, const KPLLine *b) {
    return a->box.x0 <= b->box.x1 && b->box.x0 <= a->box.x1;
}

/// Whether two lines are set in clearly different type sizes (a heading, a footnote). Both the median and the
/// largest sizes must differ: a small-caps line whose letters are all small capitals has a smaller largest size
/// than one with a capital or a comma in it, but the same median, and is still the same type.
static int kpl_lines_differ_in_size(const KPLLine *a, const KPLLine *b) {
    float largerMax = kpl_maxf(a->maxSize, b->maxSize);
    float smallerMax = kpl_minf(a->maxSize, b->maxSize);
    float largerMedian = kpl_maxf(a->size, b->size);
    float smallerMedian = kpl_minf(a->size, b->size);
    return largerMax > smallerMax * 1.15f && largerMedian > smallerMedian * 1.15f;
}

/// Pitch-to-size ratios of consecutive lines that could belong to one paragraph (same size, below, overlapping).
static size_t kpl_collect_pitch_ratios(const KPLPage *page, float *out, size_t capacity) {
    size_t count = 0;
    for (size_t index = 1; index < page->lineCount && count < capacity; index++) {
        const KPLLine *upper = &page->lines[index - 1];
        const KPLLine *lower = &page->lines[index];
        if (upper->whitespaceOnly || lower->whitespaceOnly) {
            continue;
        }
        float larger = kpl_maxf(upper->maxSize, lower->maxSize);
        float smaller = kpl_minf(upper->maxSize, lower->maxSize);
        if (!(smaller > 0.0f) || kpl_lines_differ_in_size(upper, lower)) {
            continue;
        }
        if (!kpl_lines_overlap_horizontally(upper, lower)) {
            continue;
        }
        float ratio = (lower->baseline - upper->baseline) / larger;
        if (ratio >= 0.8f && ratio <= 4.0f) {
            out[count++] = ratio;
        }
    }
    return count;
}

/// The in-paragraph pitch: the smallest pitch that a good share of line pairs use. Paragraph gaps are larger and
/// rarer than line gaps, so the lowest well-populated cluster is the line gap. Returns 0 when there are too few
/// pairs to say, and when every gap is a blank line (2.5 sizes or more) with no wrapped pair. Those two zeros are
/// not the same: `*blankLine` is set only for the second, so a caller can use ordinary single spacing even when the
/// document's pitch is larger. Pass NULL to treat both as unknown. A tighter pair of at most 1.6 sizes, when the
/// blank line is the populated cluster and that pair is too small to be the cluster itself, is still the line pitch
/// (one wrapped line against blank-line gaps). A double-spaced pair (under 2.5) beside blank lines is not a
/// blank-line page: `*blankLine` stays clear and the caller keeps the document pitch. Double spacing, about 2.0
/// to 2.3 sizes, is under 2.5 and stays.
static float kpl_cluster_pitch(float *ratios, size_t count, int *blankLine) {
    if (blankLine != NULL) {
        *blankLine = 0;
    }
    if (count < 3) {
        // One or two gaps, every one a blank line, is still that evidence. A short sample of ordinary
        // leading is not: the caller keeps the document pitch.
        if (blankLine != NULL && count > 0) {
            int allBlank = 1;
            for (size_t index = 0; index < count; index++) {
                if (ratios[index] < 2.5f) {
                    allBlank = 0;
                    break;
                }
            }
            if (allBlank) {
                *blankLine = 1;
            }
        }
        return 0.0f;
    }
    qsort(ratios, count, sizeof(float), kpl_compare_float);
    size_t needed = (size_t)ceilf(0.2f * (float)count);
    if (needed < 2) {
        needed = 2;
    }
    const float window = 0.12f;
    float populated = ratios[count / 2];
    for (size_t start = 0; start < count; start++) {
        size_t end = start;
        while (end < count && ratios[end] <= ratios[start] + window) {
            end++;
        }
        if (end - start >= needed) {
            populated = ratios[start + (end - start) / 2];
            break;
        }
    }
    size_t tightEnd = 0;
    while (tightEnd < count && ratios[tightEnd] <= ratios[0] + window) {
        tightEnd++;
    }
    float tight = ratios[tightEnd / 2];
    // A blank-line gap is not the line pitch. A wrapped pair of at most 1.6 sizes is. Every gap has to be a
    // blank line before the caller switches to single spacing: a double-spaced pair (the smallest gap under
    // 2.5) beside blank lines keeps the document pitch instead.
    if (populated >= 2.5f) {
        if (tightEnd < needed && tight <= 1.6f) {
            return tight;
        }
        if (blankLine != NULL && ratios[0] >= 2.5f) {
            *blankLine = 1;
        }
        return 0.0f;
    }
    return populated;
}

// MARK: - Layout: lines -> blocks

typedef struct {
    float pageWidth;
    float pageLeft;
    float pageRight;
    float measure;
} KPLPageMetrics;

static float kpl_page_measure(const KPLPage *page, float *scratch) {
    float pageWidth = page->pageBox.x1 - page->pageBox.x0;
    size_t count = 0;
    for (size_t index = 0; index < page->lineCount; index++) {
        const KPLLine *line = &page->lines[index];
        float width = line->box.x1 - line->box.x0;
        if (!line->whitespaceOnly && width > 0.0f) {
            scratch[count++] = width;
        }
    }
    if (count == 0) {
        return pageWidth * 0.65f;
    }
    qsort(scratch, count, sizeof(float), kpl_compare_float);
    float p90 = scratch[(size_t)(0.9f * (float)(count - 1))];
    return p90 >= pageWidth * 0.45f ? p90 : kpl_maxf(p90, pageWidth * 0.65f);
}

/// A line visibly centered on the page: narrower than the prose measure, inset from both edges, balanced.
static int kpl_line_centered(const KPLLine *line, const KPLPageMetrics *metrics) {
    if (line->whitespaceOnly || metrics->pageWidth < 1.0f || metrics->measure < 1.0f) {
        return 0;
    }
    float width = line->box.x1 - line->box.x0;
    if (width <= 0.0f || width >= metrics->measure * 0.85f) {
        return 0;
    }
    float leftMargin = line->box.x0 - metrics->pageLeft;
    float rightMargin = metrics->pageRight - line->box.x1;
    if (leftMargin <= metrics->pageWidth * 0.10f || rightMargin <= metrics->pageWidth * 0.10f) {
        return 0;
    }
    return fabsf(leftMargin - rightMargin) <= metrics->pageWidth * 0.08f;
}

/// Whether text other than the block's own lines stands left of the block, between `left` and its left edge and
/// within its height (an initial too large to be joined as a drop cap, a side note): the block's lines are set beside
/// it, not inset.
static int kpl_text_beside_block(const KPLPage *page, const KPLBlock *block, float left) {
    for (size_t index = 0; index < page->lineCount; index++) {
        if (index >= block->firstLine && index < block->firstLine + block->lineCount) {
            continue;
        }
        const KPLLine *other = &page->lines[index];
        if (!other->whitespaceOnly && other->box.x1 <= block->box.x0 + 1.0f && other->box.x1 > left
            && other->box.y0 < block->box.y1 && other->box.y1 > block->box.y0) {
            return 1;
        }
    }
    return 0;
}

/// Two lines that start at one edge, within `slack`: the left edge, or the right edge when both are right to left.
static int kpl_lines_share_edge(const KPLLine *a, const KPLLine *b, float slack) {
    if (a->rtl && b->rtl) {
        return fabsf(a->box.x1 - b->box.x1) <= slack;
    }
    return fabsf(a->box.x0 - b->box.x0) <= slack;
}

/// Whether line `index` opens a new paragraph below a block of one line that starts at the same indent: a one-line
/// paragraph followed by an indented paragraph, whose own next line returns to the margin. The one line must end
/// well short of the next paragraph's lines, as a paragraph's last line does. (Left-to-right text; a right-to-left
/// one-liner ends at the margin, where its next paragraph's indent shows.) A hanging indent set with no space
/// between paragraphs looks the same and is split too; see docs/cleanroom/REVIEW-LATER.md.
static int kpl_indent_follows_one_liner(const KPLPage *page, size_t index, float size, float pageWidth) {
    if (index < 1 || index + 1 >= page->lineCount) {
        return 0;
    }
    const KPLLine *previous = &page->lines[index - 1];
    const KPLLine *line = &page->lines[index];
    const KPLLine *next = &page->lines[index + 1];
    if (previous->rtl || line->rtl || next->rtl || next->whitespaceOnly || kpl_lines_differ_in_size(line, next)) {
        return 0;
    }
    float pitch = line->baseline - previous->baseline;
    float nextPitch = next->baseline - line->baseline;
    // The new paragraph's own lines are no farther apart than it is from the one-liner (a paragraph gap can only
    // come before it): a line after it set farther down opens a paragraph of its own, as in a chat log.
    if (fabsf(line->box.x0 - previous->box.x0) > 0.2f * size || nextPitch < 0.5f * size
        || nextPitch > pitch + 0.1f * size) {
        return 0;
    }
    float indent = line->box.x0 - next->box.x0;
    float rightEdge = kpl_maxf(line->box.x1, next->box.x1);
    // The new paragraph's first line runs on to near where the line after it ends, as a wrapped line does (in ragged
    // text it can stop a long word short); a much shorter line there is the last line of an inset block (a two-line
    // block quote), not a paragraph's start.
    return indent >= 0.9f * size && indent <= pageWidth * 0.35f
        && previous->box.x1 < rightEdge - 2.0f * size && line->box.x1 >= next->box.x1 - 6.0f * size;
}

/// The width of a line's first word, its glyphs up to the first space (the whole line if it has none).
static float kpl_first_word_width(const KPLPage *page, const KPLLine *line) {
    float left = FLT_MAX;
    float right = -FLT_MAX;
    for (size_t index = 0; index < line->charCount; index++) {
        const KPLChar *ch = &page->chars[line->firstChar + index];
        if (kpl_char_is_space(ch)) {
            break;
        }
        left = kpl_minf(left, ch->box.x0);
        right = kpl_maxf(right, ch->box.x1);
    }
    return right > left ? right - left : 0.0f;
}

/// Whether the line after lines[index] starts at `edge`, a line's pitch or so below it (no more than 1.5 times the
/// step from the line before): at the paragraph indent edge, the long line that reached the margin wrapped inside a
/// block set in on the left only; at the text's left edge, it opened a paragraph.
static int kpl_continues_at(const KPLPage *page, size_t index, float size, float edge) {
    if (index == 0 || index + 1 >= page->lineCount || edge == FLT_MAX) {
        return 0;
    }
    const KPLLine *previous = &page->lines[index - 1];
    const KPLLine *line = &page->lines[index];
    const KPLLine *next = &page->lines[index + 1];
    float step = line->baseline - previous->baseline;
    float nextStep = next->baseline - line->baseline;
    return !next->whitespaceOnly && !next->rtl && fabsf(next->box.x0 - edge) <= 0.5f * size
        && nextStep >= 0.5f * size && nextStep <= 1.5f * step;
}

/// Whether lines[index], from the paragraph indent edge, wrapped inside a ragged block set in on the left only:
/// it stops short of the margin, the next line goes on at that edge (kpl_continues_at), and that line's first word
/// would not have fitted after it; and the line after that does not go on at the margin (`textLeft`), as the first
/// line of the next paragraph would. A one-line paragraph that fills the measure does not wrap.
static int kpl_wraps_in_left_inset(const KPLPage *page, size_t index, float size, float indentEdge,
                                   float textLeft, float textRight) {
    if (!kpl_continues_at(page, index, size, indentEdge)) {
        return 0;
    }
    const KPLLine *line = &page->lines[index];
    return line->box.x1 < textRight - 0.25f * size
        && line->box.x1 + 0.25f * size + kpl_first_word_width(page, &page->lines[index + 1])
               > textRight + 0.25f * size
        && !kpl_continues_at(page, index + 1, size, textLeft);
}

/// Whether letters[0..count) spell a Roman numeral the usual way ("II", "XIV", "MCMXC"), not merely use its letters
/// ("DID", "MILD"): the value they read as, written out again, gives the same letters.
static int kpl_is_roman_numeral(const char *letters, size_t count) {
    static const int values[] = {1000, 900, 500, 400, 100, 90, 50, 40, 10, 9, 5, 4, 1};
    static const char *const marks[] = {"M", "CM", "D", "CD", "C", "XC", "L", "XL", "X", "IX", "V", "IV", "I"};
    if (count == 0 || count > 15) {
        return 0;
    }
    int value = 0;
    for (size_t index = 0; index < count; index++) {
        int here = 0, next = 0;
        for (int mark = 0; mark < 13; mark++) {
            here = marks[mark][1] == '\0' && marks[mark][0] == letters[index] ? values[mark] : here;
            next = index + 1 < count && marks[mark][1] == '\0' && marks[mark][0] == letters[index + 1]
                ? values[mark] : next;
        }
        value += here < next ? -here : here;
    }
    if (value <= 0 || value >= 4000) {
        return 0;
    }
    char written[16];
    size_t length = 0;
    for (int mark = 0; mark < 13; mark++) {
        while (value >= values[mark]) {
            for (const char *letter = marks[mark]; *letter != '\0'; letter++) {
                if (length >= sizeof(written)) {
                    return 0;
                }
                written[length++] = *letter;
            }
            value -= values[mark];
        }
    }
    return length == count && memcmp(written, letters, count) == 0;
}

/// Whether `line`, set at the page's left text edge wholly left of the one-line block `current` that opens at the
/// paragraph indent edge, is that paragraph's second line: a word too long to fit at the end of the first line
/// (which ends within the line's own width of the right text edge). A short last word wrapped there ends left of
/// the indent and would otherwise read as set beside the block. A number alone ("12", "II", "3.", "4)"; not "I.",
/// nor "1952." that ends a sentence) is a page number, a heading or a list's mark, not a paragraph's last word.
static int kpl_wrapped_after_indent(const KPLPage *page, const KPLBlock *current, const KPLLine *previous,
                                    const KPLLine *line, float size, float indentEdge, float textLeft,
                                    float textRight) {
    if (!(current->lineCount == 1 && !line->rtl && !previous->rtl && indentEdge < FLT_MAX
          && fabsf(current->box.x0 - indentEdge) <= 0.5f * size && fabsf(line->box.x0 - textLeft) <= 0.5f * size
          && previous->box.x1 + (line->box.x1 - line->box.x0) > textRight - 0.5f * size)) {
        return 0;
    }
    size_t marks = 0, digits = 0, numerals = 0, closers = 0;
    char roman[16];
    for (size_t index = 0; index < line->charCount; index++) {
        const KPLChar *ch = &page->chars[line->firstChar + index];
        if (kpl_char_is_space(ch)) {
            continue;
        }
        uint32_t code = ch->code;
        marks++;
        if (closers > 0) {
            return 1;  // something after the closing mark: a word
        }
        if (code >= '0' && code <= '9') {
            digits++;
        } else if (code == 'I' || code == 'V' || code == 'X' || code == 'L' || code == 'C' || code == 'D'
                   || code == 'M') {
            if (numerals < sizeof(roman)) {
                roman[numerals] = (char)code;
            }
            numerals++;
        } else if ((code == '.' || code == ')') && marks > 1) {
            closers++;
        } else {
            return 1;
        }
    }
    int number = (digits > 0 && numerals == 0 && (closers == 0 || digits <= 2))
        || (numerals >= 2 && digits == 0 && kpl_is_roman_numeral(roman, numerals));
    return marks == 0 || !number;
}

/// The drop cap joined to the start of `line` (see kpl_join_drop_caps), or NULL. The initial stands at the
/// paragraph's margin, outside the line's box.
static const KPLChar *kpl_line_drop_cap(const KPLPage *page, const KPLLine *line) {
    if (line->charCount == 0 || !(line->size > 0.0f)) {
        return NULL;
    }
    const KPLChar *first = &page->chars[line->firstChar];
    if (kpl_char_is_space(first) || first->size < KPL_DROP_CAP_LINE_RATIO * line->size
        || !(first->box.x0 < line->box.x0)) {
        return NULL;
    }
    return first;
}

static void kpl_block_add_line(KPLBlock *block, const KPLLine *line) {
    if (block->lineCount == 0) {
        block->box = line->box;
    } else {
        block->box.x0 = kpl_minf(block->box.x0, line->box.x0);
        block->box.y0 = kpl_minf(block->box.y0, line->box.y0);
        block->box.x1 = kpl_maxf(block->box.x1, line->box.x1);
        block->box.y1 = kpl_maxf(block->box.y1, line->box.y1);
    }
    block->lineCount++;
}

/// Where the page's paragraphs start their first line: the left edge (most often seen, within a point) of a left to
/// right line followed, with no space between, by one at the page's leftmost edge, set 0.9 to 6 ems right of it.
/// No space means a baseline step within the page's break ratio (the step, in sizes, that parts paragraphs; so
/// 1.5 and double line spacing count) and at most 1.6 sizes otherwise. FLT_MAX when no paragraph on the page opens
/// that way. `scratch` holds page->lineCount floats.
static float kpl_page_indent_edge(const KPLPage *page, float breakRatio, float *scratch) {
    float leftmost = FLT_MAX;
    for (size_t index = 0; index < page->lineCount; index++) {
        const KPLLine *line = &page->lines[index];
        if (!line->whitespaceOnly && !line->rtl) {
            leftmost = kpl_minf(leftmost, line->box.x0);
        }
    }
    size_t count = 0;
    for (size_t index = 0; index + 1 < page->lineCount; index++) {
        const KPLLine *line = &page->lines[index];
        const KPLLine *next = &page->lines[index + 1];
        float size = line->size > 0.0f ? line->size : 10.0f;
        if (line->whitespaceOnly || next->whitespaceOnly || line->rtl || next->rtl
            || next->box.x0 > leftmost + 0.5f * size || kpl_lines_differ_in_size(line, next)
            || next->baseline - line->baseline > kpl_maxf(1.6f, breakRatio) * size) {
            continue;
        }
        float indent = line->box.x0 - next->box.x0;
        if (indent >= 0.9f * size && indent <= 6.0f * size) {
            scratch[count++] = line->box.x0;
        }
    }
    float best = FLT_MAX;
    size_t bestVotes = 0;
    for (size_t index = 0; index < count; index++) {
        size_t votes = 0;
        for (size_t other = 0; other < count; other++) {
            votes += fabsf(scratch[other] - scratch[index]) <= 1.0f;
        }
        if (votes > bestVotes) {
            bestVotes = votes;
            best = scratch[index];
        }
    }
    return best;
}

/// Whether two lines that both start at the page's paragraph indent edge read as lines of a block inset by that
/// same amount (a quote or letter set in as far as the paragraphs' first lines), not a short paragraph and the
/// next one's first line: the first ends within 3 ems of the inset block's right edge (`insetRight`, as far in from
/// the text's right edge as the indent is from its left; ragged text leaves about a word short of it, and a line of
/// dialogue mostly ends further left) and the second does not pass it, or the first runs the full measure to
/// `textRight` (a block inset on the left only; a paragraph of one full line is rare). Only a block's last line
/// ends well short of its right edge, so a second line a quarter of the inset measure short, followed by another
/// such line at that edge (`next`, NULL at the page's end), starts a run of dialogue lines, not a quote's end.
static int kpl_inset_by_indent(const KPLLine *previous, const KPLLine *line, const KPLLine *next, float size,
                               float indentEdge, float insetRight, float textRight) {
    if (previous->rtl || line->rtl) {
        return 0;
    }
    float shortRight = insetRight - 0.25f * (insetRight - indentEdge);  // a quarter of the inset measure short
    if (line->box.x1 < shortRight && next != NULL && !next->rtl && !next->whitespaceOnly
        && fabsf(next->box.x0 - indentEdge) <= 0.5f * size && next->box.x1 < shortRight
        && next->baseline - line->baseline <= 1.5f * (line->baseline - previous->baseline)) {
        return 0;
    }
    if (previous->box.x1 >= textRight - 0.5f * size) {
        return 1;
    }
    return previous->box.x1 >= insetRight - 3.0f * size && previous->box.x1 <= insetRight + 0.5f * size
        && line->box.x1 <= insetRight + 0.5f * size;
}

static KPLError kpl_build_blocks(KPLPage *page, float documentPitch) {
    free(page->blocks);
    page->blocks = NULL;
    page->blockCount = 0;
    if (page->lineCount == 0) {
        return KPL_OK;
    }
    float *scratch = kpl_malloc(page->lineCount * sizeof(float));
    KPLBlock *blocks = kpl_malloc(page->lineCount * sizeof(KPLBlock));
    if (scratch == NULL || blocks == NULL) {
        free(scratch);
        free(blocks);
        return KPL_ERR_MEMORY;
    }

    KPLPageMetrics metrics;
    metrics.pageLeft = page->pageBox.x0;
    metrics.pageRight = page->pageBox.x1;
    metrics.pageWidth = page->pageBox.x1 - page->pageBox.x0;
    metrics.measure = kpl_page_measure(page, scratch);

    // In-paragraph pitch: this page's own when it has enough lines and agrees with the document, else the
    // document's. A page whose gaps are blank lines, with no wrapped pair, uses ordinary single spacing even
    // when another page has set a larger document pitch: a double-spaced page must not glue those lines.
    // A double-spaced pair beside those gaps is not a blank-line page, and the document pitch stands.
    // Too few ordinary gaps still use the document pitch.
    size_t ratioCount = kpl_collect_pitch_ratios(page, scratch, page->lineCount);
    int blankLine = 0;
    float pagePitch = kpl_cluster_pitch(scratch, ratioCount, &blankLine);
    float pitch;
    if (blankLine) {
        pitch = 1.25f;
    } else if (pagePitch > 0.0f && (documentPitch <= 0.0f || pagePitch <= documentPitch * 1.3f)) {
        pitch = pagePitch;
    } else if (documentPitch > 0.0f) {
        pitch = documentPitch;
    } else {
        pitch = 1.25f;
    }
    float breakRatio = pitch + kpl_maxf(0.2f, pitch * 0.15f);
    float indentEdge = kpl_page_indent_edge(page, breakRatio, scratch);
    // The page's left and right text edges (left-to-right lines), and where a block inset from both by the
    // paragraph indent would end on the right.
    float textLeft = FLT_MAX;
    float textRight = -FLT_MAX;
    for (size_t index = 0; index < page->lineCount; index++) {
        const KPLLine *line = &page->lines[index];
        if (!line->whitespaceOnly && !line->rtl) {
            textLeft = kpl_minf(textLeft, line->box.x0);
            textRight = kpl_maxf(textRight, line->box.x1);
        }
    }
    float insetRight = indentEdge < FLT_MAX && textLeft < textRight ? textRight - (indentEdge - textLeft) : -FLT_MAX;

    size_t blockCount = 0;
    KPLBlock *current = NULL;
    float bodyLeft = 0.0f;   // smallest left edge of the block's lines after its first
    float bodyRight = 0.0f;  // largest right edge of the block's lines after its first (right-to-left indents)
    float blockCapLeft = FLT_MAX;      // left edge of the drop cap that opens the block, if one does
    float blockCapBaseline = FLT_MAX;  // and its baseline
    float blockLeftHigh = 0.0f;        // largest left edge of the block's lines (its smallest is box.x0)
    for (size_t index = 0; index < page->lineCount; index++) {
        const KPLLine *line = &page->lines[index];
        const KPLChar *lineCap = kpl_line_drop_cap(page, line);
        int startBlock = (current == NULL) || lineCap != NULL;  // a drop cap opens its paragraph
        if (!startBlock) {
            const KPLLine *previous = &page->lines[index - 1];
            // Each line's largest size is what its leading was set for: small caps set most letters smaller
            // than the line's capitals and punctuation, and must not read as a smaller type with a larger gap.
            float size = kpl_maxf(previous->maxSize, line->maxSize);
            float smaller = kpl_minf(previous->maxSize, line->maxSize);
            if (!(size > 0.0f)) {
                size = 10.0f;
            }
            float pitchHere = line->baseline - previous->baseline;
            // A line wrapped beside a drop cap starts right of the initial, which is its real left edge: a short
            // last line there must not look centred.
            KPLLine previousSeen = *previous;
            KPLLine lineSeen = *line;
            if (previous->baseline <= blockCapBaseline + 0.5f * size) {
                previousSeen.box.x0 = kpl_minf(previousSeen.box.x0, blockCapLeft);
            }
            if (line->baseline <= blockCapBaseline + 0.5f * size) {
                lineSeen.box.x0 = kpl_minf(lineSeen.box.x0, blockCapLeft);
            }
            int previousCentered = kpl_line_centered(&previousSeen, &metrics);
            int lineCentered = kpl_line_centered(&lineSeen, &metrics);
            // A line from the paragraph indent edge that the next line goes on from at the margin is a paragraph's
            // first line, however balanced its two ends look on a ragged page: after a centred line set elsewhere
            // (a dinkus, a heading), it is not centred too.
            if (previousCentered && lineCentered && !line->rtl && indentEdge < FLT_MAX
                && fabsf(previous->box.x0 - indentEdge) > 0.5f * size
                && fabsf(line->box.x0 - indentEdge) <= 0.5f * size && kpl_continues_at(page, index, size, textLeft)) {
                lineCentered = 0;
            }
            if (line->whitespaceOnly || previous->whitespaceOnly) {
                startBlock = 1;  // a blank paragraph stands alone
            } else if (pitchHere < 0.5f * size) {
                startBlock = 1;  // same baseline or above: reading order jumped; never merge
            } else if (smaller > 0.0f && kpl_lines_differ_in_size(previous, line)) {
                startBlock = 1;  // type size changed (heading, footnote)
            } else if (pitchHere / size > breakRatio) {
                startBlock = 1;  // vertical space larger than a line gap
            } else if (line->box.x0 > current->box.x1 + size
                       || (line->box.x1 < kpl_minf(current->box.x0, blockCapLeft) - size
                           && !kpl_wrapped_after_indent(page, current, previous, line, size, indentEdge, textLeft,
                                                        textRight))) {
                startBlock = 1;  // beside, not below, the block (whose drop cap is its left edge)
            } else if (current->lineCount >= 2 && blockCapLeft == FLT_MAX && !line->rtl && !previous->rtl
                       && !(previousCentered && lineCentered) && blockLeftHigh - current->box.x0 <= 0.5f * size
                       && fabsf(current->box.x0 - indentEdge) > 0.5f * size
                       && line->box.x0 < current->box.x0 - 0.9f * size
                       && line->box.x1 >= current->box.x1 - 0.5f * size
                       && !kpl_text_beside_block(page, current, line->box.x0)) {
                // Out of an inset: every line so far starts at one edge set in from this one, and this line runs
                // at least as far right as they do (body text after an inset quote or a run of inset lines). At the
                // edge where the page's paragraphs start their first line, the lines are a paragraph (after a run
                // of one-line ones) that opened at its first-line indent and goes on at the margin. Lines set beside
                // other text (a large initial) are not inset. A centred stanza's longer line, and a ragged right-set
                // block's, start further left and stay.
                startBlock = 1;
            } else if ((current->lineCount >= 2 || current->box.x1 > insetRight + 0.5f * size)
                       && blockCapLeft == FLT_MAX && !line->rtl && !previous->rtl
                       && blockLeftHigh - current->box.x0 <= 0.5f * size
                       && fabsf(current->box.x0 - indentEdge) <= 0.5f * size
                       && fabsf(line->box.x0 - indentEdge) <= 0.5f * size
                       && (line->box.x1 > insetRight + size
                           || (current->lineCount == 1 && current->box.x1 > insetRight + 0.5f * size
                               && line->box.x1 > insetRight))
                       && (current->box.x1 <= insetRight + 0.5f * size
                               ? !kpl_wraps_in_left_inset(page, index, size, indentEdge, textLeft, textRight)
                               : kpl_continues_at(page, index, size, textLeft))) {
                // Lines that all start at the paragraph indent edge and stay within an inset block's right edge
                // (kpl_inset_by_indent: a quote set in as far as the first lines, or a run of short lines), then a
                // line from that edge reaching past it, which no line of such a block does: the first line of the
                // next paragraph. Unless the line after it starts at that edge again: a block set in on the left
                // only (verse, a letter) whose long line ran to the margin and wrapped. Once such a block has a
                // long line, a line from that edge is a paragraph's first only when the next goes on at the margin.
                startBlock = 1;
            } else if (previousCentered != lineCentered
                       && !(kpl_lines_share_edge(&previousSeen, &lineSeen, 0.5f * size)
                            && (fabsf(lineSeen.box.x0 - indentEdge) > 0.5f * size
                                || kpl_inset_by_indent(previous, line,
                                                       index + 1 < page->lineCount ? &page->lines[index + 1] : NULL,
                                                       size, indentEdge, insetRight, textRight)
                                || (current->lineCount >= 2 && previous->box.x1 > insetRight + size
                                    && previous->box.x1 < textRight - 0.25f * size
                                    && previous->box.x1 + 0.25f * size + kpl_first_word_width(page, line)
                                           > textRight + 0.25f * size
                                    && !kpl_continues_at(page, index, size, textLeft))))
                       && !(!line->rtl && fabsf(previous->box.x0 - indentEdge) <= 0.5f * size
                            && line->box.x0 < indentEdge - 0.9f * size)) {
                // Alignment changed. Two lines that start at one edge (the left, or the right in right-to-left
                // text) are set flush, however inset: a block quote's full first line passes the centred test,
                // its short last line does not. At the edge where the page's paragraphs start their first line
                // the two are a short paragraph (a line of dialogue) and the next one, unless they are lines of a
                // quote set in by the indent (kpl_inset_by_indent), or the first, in a block of two lines or more,
                // runs past an inset's right edge but stops short of the margin, the second's first word would not
                // have fitted after it, and the second does not go on at the margin: a ragged block set in on the
                // left only, wrapping (a long one-line paragraph and the next look the same; one that fills the
                // measure is a paragraph). A line there followed by one at the margin is a paragraph's first line
                // and its second, however balanced the first looks.
                startBlock = 1;
            } else if (!(previousCentered && lineCentered)) {
                // First-line indent: this line starts clearly inside the block's body, on the left of
                // left-to-right text and on the right of right-to-left text (whose short last lines end at the
                // right margin, so its left edges say nothing).
                float indent;
                if (line->rtl && previous->rtl) {
                    float reference = current->lineCount >= 2 ? bodyRight : previous->box.x1;
                    indent = reference - line->box.x1;
                } else {
                    float reference = current->lineCount >= 2 ? bodyLeft : previous->box.x0;
                    // Lines beside a drop cap start right of it; the first line below it starts at the initial's
                    // own left edge, the paragraph's margin.
                    if (line->baseline > blockCapBaseline + 0.5f * size) {
                        reference = kpl_minf(reference, blockCapLeft);
                    }
                    indent = line->box.x0 - reference;
                }
                if (indent >= 0.9f * size && indent <= metrics.pageWidth * 0.35f) {
                    startBlock = 1;
                } else if (current->lineCount == 1 && blockCapLeft == FLT_MAX
                           && kpl_indent_follows_one_liner(page, index, size, metrics.pageWidth)) {
                    // (Lines beside a drop cap start right of it and the line below returns to the initial's edge:
                    // that is no one-line paragraph.)
                    startBlock = 1;
                }
            }
        }
        if (startBlock) {
            current = &blocks[blockCount++];
            memset(current, 0, sizeof(*current));
            current->firstLine = index;
            bodyLeft = line->box.x0;
            bodyRight = line->box.x1;
            blockCapLeft = lineCap != NULL ? lineCap->box.x0 : FLT_MAX;
            blockCapBaseline = lineCap != NULL ? lineCap->baseline : FLT_MAX;
            blockLeftHigh = line->box.x0;
        } else {
            blockLeftHigh = kpl_maxf(blockLeftHigh, line->box.x0);
            bodyLeft = current->lineCount == 1 ? line->box.x0 : kpl_minf(bodyLeft, line->box.x0);
            bodyRight = current->lineCount == 1 ? line->box.x1 : kpl_maxf(bodyRight, line->box.x1);
        }
        kpl_block_add_line(current, line);
    }
    free(scratch);
    page->blocks = blocks;
    page->blockCount = blockCount;
    return KPL_OK;
}

// MARK: - Layout: line order on turned pages, drop caps

/// Rebuilds the page's characters so that line `order[i]` comes i-th, each line's characters still together.
static KPLError kpl_reorder_lines(KPLPage *page, const size_t *order) {
    KPLChar *chars = kpl_malloc((page->charCount + 1) * sizeof(KPLChar));
    KPLLine *lines = kpl_malloc((page->lineCount + 1) * sizeof(KPLLine));
    if (chars == NULL || lines == NULL) {
        free(chars);
        free(lines);
        return KPL_ERR_MEMORY;
    }
    size_t charAt = 0;
    for (size_t index = 0; index < page->lineCount; index++) {
        KPLLine line = page->lines[order[index]];
        if (line.charCount > 0) {
            memcpy(chars + charAt, page->chars + line.firstChar, line.charCount * sizeof(KPLChar));
        }
        line.firstChar = charAt;
        charAt += line.charCount;
        lines[index] = line;
    }
    free(page->chars);
    free(page->lines);
    page->chars = chars;
    page->charCount = charAt;
    page->lines = lines;
    return KPL_OK;
}

/// On a page read turned (its text runs down or up the page, or upside down), PDFium orders the lines of a column
/// by their place across the screen, which for text running down the page is last line first. Geometry proves the
/// order there: a run of lines of one column that each sit above the one before runs backwards, so it is reversed.
/// Lines on one baseline and lines in other columns (no horizontal overlap) end a run; the order of columns and of
/// separate runs is kept.
static KPLError kpl_restore_turned_order(KPLPage *page) {
    if (page->lineCount < 2) {
        return KPL_OK;
    }
    size_t *order = kpl_malloc(page->lineCount * sizeof(size_t));
    if (order == NULL) {
        return KPL_ERR_MEMORY;
    }
    int reversedAny = 0;
    size_t start = 0;
    while (start < page->lineCount) {
        size_t end = start + 1;
        while (end < page->lineCount) {
            const KPLLine *upper = &page->lines[end - 1];
            const KPLLine *line = &page->lines[end];
            float size = kpl_maxf(kpl_maxf(upper->size, line->size), 0.1f);
            int climbs = line->baseline < upper->baseline - 0.5f * size
                && line->box.x0 <= upper->box.x1 && upper->box.x0 <= line->box.x1;
            if (!climbs || upper->whitespaceOnly || line->whitespaceOnly) {
                break;
            }
            end++;
        }
        for (size_t index = start; index < end; index++) {
            order[index] = end - 1 - (index - start);
        }
        reversedAny |= end - start > 1;
        start = end;
    }
    KPLError error = reversedAny ? kpl_reorder_lines(page, order) : KPL_OK;
    free(order);
    return error;
}

/// The number of non-space characters of a line, and whether one of them is a left-to-right letter or a digit (an
/// initial can be the first figure of a number).
static size_t kpl_line_glyphs(const KPLPage *page, const KPLLine *line, int *hasLetter) {
    size_t count = 0;
    *hasLetter = 0;
    for (size_t index = 0; index < line->charCount; index++) {
        const KPLChar *ch = &page->chars[line->firstChar + index];
        if (!kpl_char_is_space(ch)) {
            count++;
            *hasLetter |= kpl_is_strong_ltr(ch->code) || kpl_is_digit(ch->code);
        }
    }
    return count;
}

/// How many lines either side, in stream order, a drop cap's first line is looked for.
#define KPL_DROP_CAP_REACH 64u

/// Drop caps: an outsized initial (one or two glyphs, at least 1.8 times the text's size) set beside the opening
/// lines of a paragraph comes out as a line of its own, drawn before or after the paragraph. It belongs at the start
/// of the topmost line that starts just right of it and lies within its height, so it is moved there (geometry
/// proves where it reads), with no space unless the gap to that line is a word space or more. That line keeps its
/// own box, baseline and sizes, so the paragraph's indent, leading and heading tests see the text beside the
/// initial, never the initial itself. Left-to-right text only.
static KPLError kpl_join_drop_caps(KPLPage *page) {
    size_t lineCount = page->lineCount;
    if (lineCount < 2) {
        return KPL_OK;
    }
    size_t *capOf = kpl_malloc(lineCount * sizeof(size_t));      // line -> the drop cap line joined to it, or SIZE_MAX
    unsigned char *joined = kpl_calloc(lineCount, 1);              // line is a drop cap joined elsewhere
    if (capOf == NULL || joined == NULL) {
        free(capOf);
        free(joined);
        return KPL_ERR_MEMORY;
    }
    for (size_t index = 0; index < lineCount; index++) {
        capOf[index] = SIZE_MAX;
    }
    size_t joinCount = 0;
    for (size_t capIndex = 0; capIndex < lineCount; capIndex++) {
        const KPLLine *cap = &page->lines[capIndex];
        int hasLetter = 0;
        size_t glyphs = cap->whitespaceOnly ? 0 : kpl_line_glyphs(page, cap, &hasLetter);
        // A line that already took an initial (a large "N" beside a larger "O") is no initial itself: joining it
        // too would leave the one it carries behind.
        if (glyphs < 1 || glyphs > 2 || !hasLetter || cap->rtl || capOf[capIndex] != SIZE_MAX) {
            continue;
        }
        size_t capFirst = cap->firstChar;
        while (kpl_char_is_space(&page->chars[capFirst])) {
            capFirst++;  // stops at the line's first glyph: it has one or two
        }
        size_t from = capIndex > KPL_DROP_CAP_REACH ? capIndex - KPL_DROP_CAP_REACH : 0;
        size_t to = lineCount - capIndex > KPL_DROP_CAP_REACH ? capIndex + KPL_DROP_CAP_REACH + 1 : lineCount;
        size_t best = SIZE_MAX;
        for (size_t index = from; index < to; index++) {
            const KPLLine *line = &page->lines[index];
            if (index == capIndex || line->whitespaceOnly || line->rtl || joined[index] || capOf[index] != SIZE_MAX
                || !(line->size > 0.0f) || cap->size < 1.8f * line->size) {
                continue;
            }
            float gap = line->box.x0 - cap->box.x1;
            int beside = line->box.x0 > cap->box.x0 && gap >= -0.3f * line->size && gap <= 2.5f * line->size;
            // Beside the initial's ink, not only its font box: a line whose baseline lies above the initial's capital
            // height (kpl_cap_ink_top) plus a little is the previous paragraph's last line, which the font box's
            // ascent can still reach.
            float capInkTop = kpl_cap_ink_top(page->chars[capFirst].code, cap->baseline, cap->size);
            int within = line->baseline >= kpl_maxf(cap->box.y0, capInkTop + 0.3f * line->size)
                && line->baseline <= cap->box.y1 && line->baseline <= cap->baseline + 0.3f * line->size;
            if (!beside || !within) {
                continue;
            }
            if (best == SIZE_MAX || line->baseline < page->lines[best].baseline - 0.3f * line->size) {
                best = index;
            }
        }
        if (best != SIZE_MAX) {
            capOf[best] = capIndex;
            joined[capIndex] = 1;
            joinCount++;
        }
    }
    KPLError error = KPL_OK;
    if (joinCount > 0) {
        // Each joined cap may bring one space with it.
        KPLChar *chars = kpl_malloc((page->charCount + joinCount + 1) * sizeof(KPLChar));
        KPLLine *lines = kpl_malloc(lineCount * sizeof(KPLLine));
        if (chars == NULL || lines == NULL) {
            free(chars);
            free(lines);
            error = KPL_ERR_MEMORY;
        } else {
            size_t charAt = 0;
            size_t lineAt = 0;
            for (size_t index = 0; index < lineCount; index++) {
                if (joined[index]) {
                    continue;
                }
                KPLLine line = page->lines[index];
                size_t first = charAt;
                if (capOf[index] != SIZE_MAX) {
                    const KPLLine *cap = &page->lines[capOf[index]];
                    const KPLChar *lastCapChar = NULL;
                    for (size_t at = 0; at < cap->charCount; at++) {
                        const KPLChar *ch = &page->chars[cap->firstChar + at];
                        if (!kpl_char_is_space(ch)) {
                            chars[charAt++] = *ch;
                            lastCapChar = ch;
                        }
                    }
                    // A word space follows the initial when whitespace stood between them before lines were
                    // trimmed (after the initial, or before the line's first character: "I" then " was"), or when
                    // the gap from the initial's advance is wider than half an em (positioned words, no glyph).
                    const KPLChar *lineFirst = line.charCount > 0 ? &page->chars[line.firstChar] : NULL;
                    int spaceMarked = lastCapChar != NULL
                        && ((lastCapChar->flags & KPL_EDGE_SPACE_AFTER) != 0
                            || (lineFirst != NULL && (lineFirst->flags & KPL_EDGE_SPACE_BEFORE) != 0));
                    if (lastCapChar != NULL
                        && (spaceMarked || line.box.x0 - kpl_advance_x1(lastCapChar) > 0.5f * line.size)) {
                        KPLChar space = *lastCapChar;
                        space.code = ' ';
                        space.flags = KPL_CHAR_GENERATED;
                        space.box.x0 = space.advanceX0 = lastCapChar->box.x1;
                        space.box.x1 = space.advanceX1 = kpl_maxf(lastCapChar->box.x1, line.box.x0);
                        chars[charAt++] = space;
                    }
                }
                if (line.charCount > 0) {
                    memcpy(chars + charAt, page->chars + line.firstChar, line.charCount * sizeof(KPLChar));
                }
                charAt += line.charCount;
                line.firstChar = first;
                line.charCount = charAt - first;
                lines[lineAt++] = line;
            }
            free(page->chars);
            free(page->lines);
            page->chars = chars;
            page->charCount = charAt;
            page->lines = lines;
            page->lineCount = lineAt;
        }
    }
    free(capOf);
    free(joined);
    return error;
}

static KPLError kpl_build_layout_frame(KPLPage *page, float documentPitch, int turned) {
    if (page == NULL) {
        return KPL_ERR_ARGUMENT;
    }
    KPLError error = kpl_build_lines(page);
    if (error == KPL_OK && turned) {
        error = kpl_restore_turned_order(page);
    }
    if (error == KPL_OK) {
        error = kpl_join_drop_caps(page);
    }
    for (size_t index = 0; index < page->charCount; index++) {
        page->chars[index].flags &= ~KPL_EDGE_MARKS;
    }
    if (error != KPL_OK) {
        return error;
    }
    return kpl_build_blocks(page, documentPitch);
}

KPLError kpl_build_layout(KPLPage *page, float documentPitch) {
    return kpl_build_layout_frame(page, documentPitch, 0);
}

// MARK: - Document pitch and page loading

/// Estimates the document's in-paragraph line pitch (see kpl_document_line_pitch) into `*pitch`, once. Returns
/// KPL_ERR_MEMORY, with `*pitch` 0 and nothing cached (the next call estimates again), when memory runs out: an
/// estimate from fewer pages than were sampled would lay every page out differently. A sample page that cannot be
/// read for any other reason is passed over.
static KPLError kpl_estimate_line_pitch(KPLDocument *document, float *pitch) {
    *pitch = 0.0f;
    if (document == NULL) {
        return KPL_OK;
    }
    if (document->linePitch >= 0.0f) {
        *pitch = document->linePitch;
        return KPL_OK;
    }
    size_t pageCount = document->pageCount;
    if (pageCount == 0) {
        document->linePitch = 0.0f;
        return KPL_OK;
    }
    // Up to 12 pages spread over the document, so front matter cannot dominate.
    const size_t maxSamples = 12;
    size_t samples = pageCount < maxSamples ? pageCount : maxSamples;
    float *ratios = NULL;
    size_t ratioCount = 0;
    size_t ratioCapacity = 0;
    KPLError error = KPL_OK;
    for (size_t sample = 0; sample < samples && error == KPL_OK; sample++) {
        size_t pageIndex = samples == 1 ? 0 : (sample * (pageCount - 1)) / (samples - 1);
        KPLPage *page = kpl_calloc(1, sizeof(KPLPage));
        if (page == NULL) {
            error = KPL_ERR_MEMORY;
            break;
        }
        kpl_load_page_into(document, pageIndex, page, 0.0f);
        if (page->error == KPL_ERR_MEMORY) {
            error = KPL_ERR_MEMORY;
        } else if (page->lineCount > 1) {
            if (kpl_reserve((void **)&ratios, &ratioCapacity, ratioCount + page->lineCount, sizeof(float))) {
                ratioCount += kpl_collect_pitch_ratios(page, ratios + ratioCount, page->lineCount);
            } else {
                error = KPL_ERR_MEMORY;
            }
        }
        kpl_page_free(page);
    }
    if (error == KPL_OK) {
        document->linePitch = kpl_cluster_pitch(ratios, ratioCount, NULL);
        *pitch = document->linePitch;
    }
    free(ratios);
    return error;
}

float kpl_document_line_pitch(KPLDocument *document) {
    float pitch = 0.0f;
    kpl_estimate_line_pitch(document, &pitch);
    return pitch;
}

KPLPage *kpl_document_load_page(KPLDocument *document, size_t pageIndex) {
    KPLPage *page = kpl_calloc(1, sizeof(KPLPage));
    if (page == NULL) {
        return NULL;
    }
    if (document == NULL || pageIndex >= document->pageCount) {
        page->error = KPL_ERR_ARGUMENT;
        return page;
    }
    float pitch = 0.0f;
    if (kpl_estimate_line_pitch(document, &pitch) != KPL_OK) {
        kpl_page_free(page);
        return NULL;
    }
    kpl_load_page_into(document, pageIndex, page, pitch);
    if (page->error == KPL_ERR_MEMORY) {
        // Memory ran out while the page was read or laid out: no page at all, never one emptied for that reason.
        kpl_page_free(page);
        return NULL;
    }
    return page;
}
