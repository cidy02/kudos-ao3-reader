// Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.
//
// See KudosPDFLayout.h. The file has three parts:
//   1. PDFium access (behind one lock): characters, fonts, vector paths, page geometry.
//   2. kpl_build_layout: characters -> lines -> blocks, from geometry alone. It never reorders characters, except
//      that a glyph drawn back into a gap of the open line goes to its place there (kpl_insertion_index).
//   3. Document-level line pitch estimate from a sample of pages.

#include "KudosPDFLayout.h"

#include <math.h>
#include <pthread.h>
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

// MARK: - Small helpers

int kpl_is_whitespace(uint32_t code) {
    return code == ' ' || code == '\t' || code == '\n' || code == '\r' || code == 0x00A0;
}

int kpl_is_strong_rtl(uint32_t code) {
    return (code >= 0x0590 && code <= 0x05FF)     // Hebrew
        || (code >= 0x0600 && code <= 0x06FF)     // Arabic
        || (code >= 0x0750 && code <= 0x077F)     // Arabic Supplement
        || (code >= 0x08A0 && code <= 0x08FF)     // Arabic Extended-A
        || (code >= 0xFB1D && code <= 0xFDFF)     // Hebrew and Arabic presentation forms A
        || (code >= 0xFE70 && code <= 0xFEFF);    // Arabic presentation forms B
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
    void *grown = realloc(*buffer, newCapacity * elementSize);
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
    KPLDocument *document = calloc(1, sizeof(KPLDocument));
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
/// divide: the derived matrix is accurate to well under a hundredth of a point.
static KPLAffine kpl_page_affine(FPDF_PAGE page, float width, float height) {
    const double scale = 64.0;
    int sizeX = (int)lround(width * scale);
    int sizeY = (int)lround(height * scale);
    int x0 = 0, y0 = 0, x1 = 0, y1 = 0, x2 = 0, y2 = 0;
    const double span = 4096.0;
    FPDF_PageToDevice(page, 0, 0, sizeX, sizeY, 0, 0.0, 0.0, &x0, &y0);
    FPDF_PageToDevice(page, 0, 0, sizeX, sizeY, 0, span, 0.0, &x1, &y1);
    FPDF_PageToDevice(page, 0, 0, sizeX, sizeY, 0, 0.0, span, &x2, &y2);
    KPLAffine m;
    m.a = (x1 - x0) / scale / span;
    m.b = (y1 - y0) / scale / span;
    m.c = (x2 - x0) / scale / span;
    m.d = (y2 - y0) / scale / span;
    m.e = x0 / scale;
    m.f = y0 / scale;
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
        KPLChar *grown = realloc(page->chars, newCapacity * sizeof(KPLChar));
        if (grown == NULL) {
            return KPL_ERR_MEMORY;
        }
        page->chars = grown;
    }
    page->chars[page->charCount++] = *ch;
    return KPL_OK;
}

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
    char *copy = malloc(length + 1);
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

    for (int index = 0; index < count; index++) {
        KPLChar ch;
        memset(&ch, 0, sizeof(ch));
        ch.font = -1;
        unsigned int unicode = FPDFText_GetUnicode(text, index);
        // A character above U+FFFF (an emoji, a mathematical letter) comes from PDFium as two indices holding its
        // UTF-16 surrogate halves at the same origin. Join them into one character with the first index's
        // geometry, and skip the second index below. A lone half stays U+FFFD.
        int joinedLowSurrogate = 0;
        if (unicode >= 0xD800 && unicode <= 0xDBFF && index + 1 < count
            && FPDFText_IsGenerated(text, index + 1) != 1) {
            unsigned int low = FPDFText_GetUnicode(text, index + 1);
            if (low >= 0xDC00 && low <= 0xDFFF) {
                unicode = 0x10000u + ((unicode - 0xD800u) << 10) + (low - 0xDC00u);
                joinedLowSurrogate = 1;
            }
        }
        if (unicode == 0x02 || (unicode < 0x20 && FPDFText_IsHyphen(text, index) == 1)) {
            // PDFium reports a hyphen that ends a line as U+0002. The PDF drew a plain hyphen there, and the
            // paragraph rules need to see it to keep a hyphenated word from being treated as a verse break.
            unicode = '-';
        }
        if (unicode == 0 || unicode > 0x10FFFF || (unicode >= 0xD800 && unicode <= 0xDFFF)) {
            unicode = 0xFFFD;
        }
        ch.code = unicode;
        int generated = FPDFText_IsGenerated(text, index) == 1;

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
                    char *big = malloc(length);
                    if (big != NULL) {
                        FPDFText_GetFontInfo(text, index, big, length, &pdfFlags);
                        size_t copyLength = sizeof(nameBuffer) - 1;
                        memcpy(nameBuffer, big, copyLength);
                        nameBuffer[copyLength] = '\0';
                        free(big);
                    }
                }
            }
            int weight = FPDFText_GetFontWeight(text, index);
            objectFont = kpl_find_or_add_font(page, &fontCapacity, nameBuffer, pdfFlags, weight);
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
            double dx = 0, dy = 0;
            kpl_direction(toPage, matrix.a, matrix.b, &dx, &dy);
            if (!(dx > 0) || fabs(dy) > 0.18 * dx) {
                ch.flags |= KPL_CHAR_ROTATED;
            }
        }
        float size = (float)(fontSize * scale);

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
        if (joinedLowSurrogate) {
            index++;  // the low surrogate half was joined into this character
        }
    }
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

/// How many quarter turns (clockwise as seen on the page, 0-3) the page's text mostly runs at: the direction most
/// non-space characters share, when more of them share it than run left to right. 0 when unsure.
static int kpl_dominant_quarter_turns(FPDF_TEXTPAGE text, const KPLAffine *toPage) {
    int count = FPDFText_CountChars(text);
    int votes[4] = { 0, 0, 0, 0 };
    for (int index = 0; index < count; index++) {
        if (FPDFText_IsGenerated(text, index) == 1 || kpl_is_whitespace(FPDFText_GetUnicode(text, index))) {
            continue;
        }
        FS_MATRIX matrix = { 1, 0, 0, 1, 0, 0 };
        if (!FPDFText_GetMatrix(text, index, &matrix)) {
            votes[0]++;
            continue;
        }
        double dx = 0, dy = 0;
        kpl_direction(toPage, matrix.a, matrix.b, &dx, &dy);
        // Page space is y-down, so +y is a quarter turn clockwise from +x.
        if (dx > 0 && fabs(dy) <= 0.18 * dx) {
            votes[0]++;
        } else if (dy > 0 && fabs(dx) <= 0.18 * dy) {
            votes[1]++;
        } else if (dx < 0 && fabs(dy) <= 0.18 * -dx) {
            votes[2]++;
        } else if (dy < 0 && fabs(dx) <= 0.18 * -dy) {
            votes[3]++;
        }
    }
    int best = 0;
    for (int turns = 1; turns < 4; turns++) {
        if (votes[turns] > votes[best]) {
            best = turns;
        }
    }
    return best;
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

/// Reads chars and vectors of one page into `page` (PDFium part, under the lock), then builds the layout.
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
    if (!(width > 0) || !(height > 0)) {
        FPDF_ClosePage(pdfPage);
        page->error = KPL_ERR_PAGE;
        kpl_unlock();
        return;
    }
    page->pageBox.x0 = 0;
    page->pageBox.y0 = 0;
    page->pageBox.x1 = width;
    page->pageBox.y1 = height;
    KPLAffine toPage = kpl_page_affine(pdfPage, width, height);

    KPLError error = KPL_OK;
    FPDF_TEXTPAGE text = FPDFText_LoadPage(pdfPage);
    if (text == NULL) {
        error = KPL_ERR_PAGE;
    } else {
        // When most of the page's text runs in another direction (a landscape page drawn turned, without
        // /Rotate), read the page in that direction: turn page space so that text runs left to right.
        int quarterTurns = kpl_dominant_quarter_turns(text, &toPage);
        if (quarterTurns != 0) {
            KPLAffine turn = kpl_quarter_turn(quarterTurns, width, height);
            toPage = kpl_multiply(&toPage, &turn);
            if (quarterTurns % 2 != 0) {
                page->pageBox.x1 = height;
                page->pageBox.y1 = width;
            }
        }
        error = kpl_read_chars(page, text, &toPage);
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
        error = kpl_build_layout(page, pitch);
    }
    if (error != KPL_OK) {
        // An unreadable page is an empty page that says why.
        free(page->chars);
        free(page->lines);
        free(page->blocks);
        free(page->vectors);
        page->chars = NULL;
        page->lines = NULL;
        page->blocks = NULL;
        page->vectors = NULL;
        page->charCount = page->lineCount = page->blockCount = page->vectorCount = 0;
        page->error = error;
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

/// Whether `ch` continues the line that ends with `previous`. `rtl` says the line is right-to-left text, which runs
/// leftward (Hebrew and Arabic come in logical order, so each letter lies left of the one before it), with digits
/// and embedded left-to-right words running rightward inside it.
static int kpl_continues_line(const KPLChar *previous, const KPLChar *ch, int breakHint, int rtl) {
    float size = kpl_maxf(previous->size, ch->size);
    float baselineShift = fabsf(ch->baseline - previous->baseline);
    int sameBaseline = baselineShift <= 0.3f * size;
    if (!sameBaseline) {
        // A superscript or subscript: smaller type, shifted by less than about half the larger size, still moving
        // along the line.
        float smaller = kpl_minf(previous->size, ch->size);
        float larger = kpl_maxf(previous->size, ch->size);
        sameBaseline = smaller < 0.85f * larger && baselineShift <= 0.6f * larger;
    }
    if (!sameBaseline) {
        return 0;
    }
    // Left-to-right text moving backwards past the previous glyph's start means a new run (another line drawn over
    // the same baseline, or text placed out of order). Never glue it onto this line.
    if (!rtl && ch->box.x0 < previous->box.x0 - 0.2f * size) {
        return 0;
    }
    // PDFium's line-break hint is believed when the next character is far away (another column).
    float gap = rtl ? kpl_maxf(ch->box.x0 - previous->box.x1, previous->box.x0 - ch->box.x1)
                    : ch->box.x0 - previous->box.x1;
    if (breakHint && gap > 3.0f * size) {
        return 0;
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

/// Where a character drawn out of stream order belongs in the open left-to-right line [start, list->count).
/// Word processors draw a glyph that the main font lacks (an emoji, a dingbat) with a fallback font after the rest
/// of its line, back inside the line, in a gap left for it. Geometry proves where it goes, so it joins the line
/// there rather than starting a line of its own. Returns 1 and sets `*index` when `ch` is on the line's baseline,
/// inside its extent, and in a gap that holds it without covering a neighbouring glyph (a second copy of a glyph
/// drawn over it, as fake bold does, never fits); 0 otherwise.
static int kpl_insertion_index(const KPLCharList *list, size_t start, const KPLChar *ch, size_t *index) {
    size_t count = list->count;
    if (count <= start) {
        return 0;
    }
    const KPLChar *last = &list->chars[count - 1];
    float size = kpl_maxf(last->size, ch->size);
    if (fabsf(ch->baseline - last->baseline) > 0.3f * size) {
        return 0;
    }
    float lineX0 = list->chars[start].box.x0;
    float lineX1 = list->chars[start].box.x1;
    for (size_t at = start + 1; at < count; at++) {
        lineX0 = kpl_minf(lineX0, list->chars[at].box.x0);
        lineX1 = kpl_maxf(lineX1, list->chars[at].box.x1);
    }
    float centre = (ch->box.x0 + ch->box.x1) * 0.5f;
    if (!(centre > lineX0 && centre < lineX1)) {
        return 0;
    }
    size_t at = start;
    while (at < count && (list->chars[at].box.x0 + list->chars[at].box.x1) * 0.5f <= centre) {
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

static float kpl_median(float *values, size_t count) {
    if (count == 0) {
        return 0.0f;
    }
    qsort(values, count, sizeof(float), kpl_compare_float);
    return values[count / 2];
}

/// Whether a word space goes between two neighbouring non-space characters of one line. `letterSpacing` is the
/// line's typical gap between letters (0 unless the line is letter-spaced), so a letter-spaced word does not come
/// out as "T h e".
static int kpl_needs_space(const KPLChar *previous, const KPLChar *ch, float letterSpacing) {
    if (kpl_is_unspaced_cjk(previous->code) && kpl_is_unspaced_cjk(ch->code)) {
        return 0;  // Chinese and Japanese put no spaces between words
    }
    float size = kpl_maxf(previous->size, ch->size);
    float gap = kpl_char_gap(previous, ch) - letterSpacing;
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
/// (text set with extra tracking), else 0. Needs a few letters to say; capped at half an em, so a line of
/// one-letter words cannot pass its word gaps off as letter spacing.
static float kpl_letter_spacing(const KPLChar *chars, size_t count, float lineSize, float *scratch) {
    size_t gapCount = 0;
    for (size_t index = 1; index < count; index++) {
        const KPLChar *previous = &chars[index - 1];
        const KPLChar *ch = &chars[index];
        if (kpl_char_is_space(previous) || kpl_char_is_space(ch)
            || ((previous->flags | ch->flags) & KPL_HINT_INSERTED) != 0
            || kpl_is_unspaced_cjk(previous->code) || kpl_is_unspaced_cjk(ch->code)) {
            continue;  // CJK ink gaps and placed glyphs say nothing about tracking
        }
        scratch[gapCount++] = kpl_char_gap(previous, ch);
    }
    if (gapCount < 6 || !(lineSize > 0.0f)) {
        return 0.0f;
    }
    float median = kpl_median(scratch, gapCount);
    if (median <= 0.05f * lineSize) {
        return 0.0f;
    }
    return kpl_minf(median, 0.5f * lineSize);
}

/// Closes the line made of chars [start, list->count): trims whitespace at both ends of a line that has other
/// characters, puts word spaces where the gaps between letters call for them, then measures the line. `spare`
/// holds at least as many characters as the line.
static int kpl_finish_line(KPLCharList *list, size_t start, KPLLineList *lines, float *scratch, KPLChar *spare) {
    size_t end = list->count;
    if (end <= start) {
        return 1;
    }
    size_t first = start;
    while (first < end && kpl_char_is_space(&list->chars[first])) {
        first++;
    }
    int whitespaceOnly = (first == end);
    if (!whitespaceOnly) {
        size_t last = end;
        while (last > first && kpl_char_is_space(&list->chars[last - 1])) {
            last--;
        }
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
    float letterSpacing = whitespaceOnly ? 0.0f : kpl_letter_spacing(spare, length, medianSize, scratch);
    if (!kpl_reserve((void **)&list->chars, &list->capacity, start + 2 * length, sizeof(KPLChar))) {
        return 0;
    }
    list->count = start;
    for (size_t index = 0; index < length; index++) {
        KPLChar ch = spare[index];
        if (index > 0 && !kpl_char_is_space(&spare[index - 1]) && !kpl_char_is_space(&ch)
            && kpl_needs_space(&spare[index - 1], &ch, letterSpacing)) {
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
        ch.flags &= ~KPL_HINTS;
        list->chars[list->count++] = ch;
    }
    end = list->count;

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

static KPLError kpl_build_lines(KPLPage *page) {
    KPLCharList out = { NULL, 0, 0 };
    KPLLineList lines = { NULL, 0, 0 };
    float *scratch = malloc((page->charCount + 1) * sizeof(float));
    KPLChar *spare = malloc((page->charCount + 1) * sizeof(KPLChar));
    if (scratch == NULL || spare == NULL) {
        free(scratch);
        free(spare);
        return KPL_ERR_MEMORY;
    }
    // Room for every input char plus one inserted space per input char.
    if (!kpl_reserve((void **)&out.chars, &out.capacity, page->charCount * 2 + 1, sizeof(KPLChar))) {
        free(scratch);
        free(spare);
        return KPL_ERR_MEMORY;
    }

    size_t lineStart = 0;
    int lineRtl = 0;     // the open line holds a right-to-left letter
    int breakHint = 0;
    int spaceHint = 0;
    int ok = 1;
    for (size_t index = 0; index < page->charCount && ok; index++) {
        KPLChar ch = page->chars[index];
        int generated = (ch.flags & KPL_CHAR_GENERATED) != 0;
        if (ch.code == '\r' || ch.code == '\n') {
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
            // Sideways or diagonal text on a page whose text runs left to right: page furniture (a margin stamp,
            // a watermark). Its boxes are in another direction, so it would only shatter into one-letter lines.
            continue;
        }
        if (ch.code == 0) {
            ch.code = 0xFFFD;
        }
        ch.flags &= ~KPL_HINTS;
        const KPLChar *previous = out.count > lineStart ? &out.chars[out.count - 1] : NULL;
        kpl_sanitize_char(&ch, previous != NULL ? previous : (out.count > 0 ? &out.chars[out.count - 1] : NULL));
        int rtl = lineRtl || kpl_is_strong_rtl(ch.code);

        if (previous != NULL && !kpl_continues_line(previous, &ch, breakHint, rtl)) {
            size_t at = 0;
            if (!rtl && kpl_insertion_index(&out, lineStart, &ch, &at)) {
                ch.flags |= KPL_HINT_INSERTED;
                ok = kpl_char_list_insert(&out, at, &ch);
                breakHint = 0;
                spaceHint = 0;
                continue;
            }
            ok = kpl_finish_line(&out, lineStart, &lines, scratch, spare);
            lineStart = out.count;
            lineRtl = 0;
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
        ok = ok && kpl_char_list_push(&out, &ch);
        breakHint = 0;
        spaceHint = 0;
    }
    if (ok) {
        ok = kpl_finish_line(&out, lineStart, &lines, scratch, spare);
    }
    free(scratch);
    free(spare);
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
/// pairs to say.
static float kpl_cluster_pitch(float *ratios, size_t count) {
    if (count < 3) {
        return 0.0f;
    }
    qsort(ratios, count, sizeof(float), kpl_compare_float);
    size_t needed = (size_t)ceilf(0.2f * (float)count);
    if (needed < 2) {
        needed = 2;
    }
    const float window = 0.12f;
    for (size_t start = 0; start < count; start++) {
        size_t end = start;
        while (end < count && ratios[end] <= ratios[start] + window) {
            end++;
        }
        if (end - start >= needed) {
            return ratios[start + (end - start) / 2];
        }
    }
    return ratios[count / 2];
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

static KPLError kpl_build_blocks(KPLPage *page, float documentPitch) {
    free(page->blocks);
    page->blocks = NULL;
    page->blockCount = 0;
    if (page->lineCount == 0) {
        return KPL_OK;
    }
    float *scratch = malloc(page->lineCount * sizeof(float));
    KPLBlock *blocks = malloc(page->lineCount * sizeof(KPLBlock));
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
    // document's. A page made only of separate one-line paragraphs would otherwise make its paragraph gap look
    // like a line gap.
    size_t ratioCount = kpl_collect_pitch_ratios(page, scratch, page->lineCount);
    float pagePitch = kpl_cluster_pitch(scratch, ratioCount);
    float pitch;
    if (pagePitch > 0.0f && (documentPitch <= 0.0f || pagePitch <= documentPitch * 1.3f)) {
        pitch = pagePitch;
    } else if (documentPitch > 0.0f) {
        pitch = documentPitch;
    } else {
        pitch = 1.25f;
    }
    float breakRatio = pitch + kpl_maxf(0.2f, pitch * 0.15f);

    size_t blockCount = 0;
    KPLBlock *current = NULL;
    float bodyLeft = 0.0f;   // smallest left edge of the block's lines after its first
    float bodyRight = 0.0f;  // largest right edge of the block's lines after its first (right-to-left indents)
    for (size_t index = 0; index < page->lineCount; index++) {
        const KPLLine *line = &page->lines[index];
        int startBlock = (current == NULL);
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
            int previousCentered = kpl_line_centered(previous, &metrics);
            int lineCentered = kpl_line_centered(line, &metrics);
            if (line->whitespaceOnly || previous->whitespaceOnly) {
                startBlock = 1;  // a blank paragraph stands alone
            } else if (pitchHere < 0.5f * size) {
                startBlock = 1;  // same baseline or above: reading order jumped; never merge
            } else if (smaller > 0.0f && kpl_lines_differ_in_size(previous, line)) {
                startBlock = 1;  // type size changed (heading, footnote)
            } else if (pitchHere / size > breakRatio) {
                startBlock = 1;  // vertical space larger than a line gap
            } else if (line->box.x0 > current->box.x1 + size || line->box.x1 < current->box.x0 - size) {
                startBlock = 1;  // beside, not below, the block
            } else if (previousCentered != lineCentered) {
                startBlock = 1;  // alignment changed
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
                    indent = line->box.x0 - reference;
                }
                if (indent >= 0.9f * size && indent <= metrics.pageWidth * 0.35f) {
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
        } else {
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

KPLError kpl_build_layout(KPLPage *page, float documentPitch) {
    if (page == NULL) {
        return KPL_ERR_ARGUMENT;
    }
    KPLError error = kpl_build_lines(page);
    if (error != KPL_OK) {
        return error;
    }
    return kpl_build_blocks(page, documentPitch);
}

// MARK: - Document pitch and page loading

float kpl_document_line_pitch(KPLDocument *document) {
    if (document == NULL) {
        return 0.0f;
    }
    if (document->linePitch >= 0.0f) {
        return document->linePitch;
    }
    document->linePitch = 0.0f;
    size_t pageCount = document->pageCount;
    if (pageCount == 0) {
        return 0.0f;
    }
    // Up to 12 pages spread over the document, so front matter cannot dominate.
    const size_t maxSamples = 12;
    size_t samples = pageCount < maxSamples ? pageCount : maxSamples;
    float *ratios = NULL;
    size_t ratioCount = 0;
    size_t ratioCapacity = 0;
    for (size_t sample = 0; sample < samples; sample++) {
        size_t pageIndex = samples == 1 ? 0 : (sample * (pageCount - 1)) / (samples - 1);
        KPLPage *page = calloc(1, sizeof(KPLPage));
        if (page == NULL) {
            break;
        }
        kpl_load_page_into(document, pageIndex, page, 0.0f);
        if (page->lineCount > 1
            && kpl_reserve((void **)&ratios, &ratioCapacity, ratioCount + page->lineCount, sizeof(float))) {
            ratioCount += kpl_collect_pitch_ratios(page, ratios + ratioCount, page->lineCount);
        }
        kpl_page_free(page);
    }
    document->linePitch = kpl_cluster_pitch(ratios, ratioCount);
    free(ratios);
    return document->linePitch;
}

KPLPage *kpl_document_load_page(KPLDocument *document, size_t pageIndex) {
    KPLPage *page = calloc(1, sizeof(KPLPage));
    if (page == NULL) {
        return NULL;
    }
    if (document == NULL || pageIndex >= document->pageCount) {
        page->error = KPL_ERR_ARGUMENT;
        return page;
    }
    float pitch = kpl_document_line_pitch(document);
    kpl_load_page_into(document, pageIndex, page, pitch);
    return page;
}
