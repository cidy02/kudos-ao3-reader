// Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.
//
// KudosPDFLayout: reads a PDF with PDFium and returns, page by page, a layout model that the paragraph rules in
// KudosPDFParagraphs run over:
//   - characters in the order the PDF's text stream gives them, each with its code point, a box, its size and
//     its style (italic, bold, drawn bold);
//   - lines (characters sharing a baseline in one run of reading order) and blocks (what a reader sees as one
//     paragraph), both built here from geometry, never by reordering text except where geometry proves the order
//     (a glyph drawn after its line, back into a gap left for it, as word processors draw fallback-font emoji,
//     joins the line at its place; a drop cap joins the start of its paragraph's first line; on a turned page, a
//     column whose lines PDFium lists bottom first is put top first); right-to-left lines keep logical order;
//   - vector drawings as boxes, marked when they are a plain rectangle or straight axis-aligned stroke.
// Coordinates are points with the origin at the page's top left and y growing downward. A page whose text runs
// another way (drawn turned without /Rotate: more lines and more characters than its left-to-right text) is turned
// in quarter turns until that text runs left to right.
// Text in one other quarter-turn direction is read in its own turned frame when it is two or more lines holding at
// least a fifth of the page's characters (a page half set sideways), or when it is the upright text of a page read
// turned (never dropped): its characters, lines and blocks come after the main ones (before them when it comes first
// in the PDF's text stream), with boxes in that frame, which `pageBox` does not describe (see `sideBox`). Single
// sideways lines (a margin stamp) and text at any other angle are left out (KPL_CHAR_ROTATED).
//
// Portable C11 with no Apple frameworks, so an Android build can call it through JNI. All PDFium calls are
// serialized by an internal lock, because PDFium is not thread-safe.

#ifndef KUDOS_PDF_LAYOUT_H
#define KUDOS_PDF_LAYOUT_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    float x0;
    float y0;
    float x1;
    float y1;
} KPLRect;

/// The page's top and bottom margin bands, as shares of its height measured from its top and bottom edges: page
/// chrome (running heads and feet, page numbers) stands in them. A line lies in the top band when its glyphs end
/// above it, in the bottom band when they start below it. Shared by the layout's running-head rule and the paragraph
/// rules (KudosPDFParagraphs) so they agree.
#define KPL_TOP_MARGIN_BAND 0.065f
#define KPL_BOTTOM_MARGIN_BAND 0.08f

/// Error codes. KPL_OK is zero; everything else is a failure the caller can show.
typedef enum {
    KPL_OK = 0,
    KPL_ERR_FILE = 1,      // file missing or unreadable
    KPL_ERR_FORMAT = 2,    // not a PDF, or damaged beyond repair
    KPL_ERR_PASSWORD = 3,  // needs a password
    KPL_ERR_SECURITY = 4,  // unsupported encryption
    KPL_ERR_PAGE = 5,      // a page could not be loaded (the page comes back empty)
    KPL_ERR_MEMORY = 6,    // memory ran out: the call fails (a page that ran out is never handed on as empty)
    KPL_ERR_ARGUMENT = 7,
    KPL_ERR_UNKNOWN = 8
} KPLError;

/// Character flags.
enum {
    KPL_CHAR_ITALIC = 1u << 0,      // font is italic (descriptor flag, font name, or slanted by its matrix)
    KPL_CHAR_BOLD = 1u << 1,        // font is bold (descriptor flag, weight, or font name)
    KPL_CHAR_DRAWN_BOLD = 1u << 2,  // text faked bold by being filled and stroked
    KPL_CHAR_GENERATED = 1u << 3,   // a space PDFium or this layer inserted between words; not in the PDF
    KPL_CHAR_BOX_REPAIRED = 1u << 4,// the glyph's own box was degenerate; `box` was rebuilt from other data
    KPL_CHAR_ROTATED = 1u << 5      // drawn in another direction than the page's text (a sideways margin note, a
                                    // diagonal watermark); kept out of lines and blocks of this frame (see
                                    // PDF_ENGINE_PDFIUM.md)
};

typedef struct {
    uint32_t code;    // Unicode scalar value (U+FFFD when the PDF gives none)
    uint32_t flags;   // KPL_CHAR_*
    KPLRect box;      // horizontal extent of the glyph, vertical extent of its font (not its ink)
    float advanceX0;  // horizontal extent of the glyph's advance (PDFium's loose box), used to measure the gaps
    float advanceX1;  // between letters; both 0 when unknown, and then `box` is used instead
    float size;       // effective font size in points
    float baseline;   // y of the baseline
    int32_t font;     // index into KPLPage.fonts, or -1
} KPLChar;

typedef struct {
    char *name;       // font name as the PDF gives it (UTF-8), may include a subset prefix
    int pdfFlags;     // font descriptor flags (PDF 1.7, 5.7.1)
    int weight;       // font weight, or -1 when unknown
    int italic;       // classified italic
    int bold;         // classified bold
} KPLFont;

/// A line's box, baseline and sizes come from its own text: a drop cap joined to the start of a line (see the top
/// of this file) is among its characters but not in its box or sizes.
typedef struct {
    KPLRect box;
    float baseline;
    float size;          // typical (median) character size on the line
    float maxSize;       // largest character size on the line (at most 1.5 x size): what the line's leading was
                         // set for (small caps set most letters smaller than the line's capitals and punctuation)
    size_t firstChar;    // index into KPLPage.chars
    size_t charCount;
    int whitespaceOnly;  // every character is whitespace
    int rtl;             // mostly right-to-left script: characters are in logical order and run leftward
} KPLLine;

typedef struct {
    KPLRect box;
    size_t firstLine;    // index into KPLPage.lines
    size_t lineCount;
} KPLBlock;

typedef struct {
    KPLRect box;
    int isRectangle;     // an axis-aligned rectangle, or a single straight axis-aligned stroke
} KPLVector;

typedef struct {
    KPLRect pageBox;     // (0, 0, width, height) after the page's crop box, rotation and any turn to its main text
    size_t sideFirstBlock;  // blocks [sideFirstBlock, sideFirstBlock + sideBlockCount) (and their lines, which are
    size_t sideBlockCount;  // contiguous) were read in a second, sideways frame; their boxes are in that frame, whose
    KPLRect sideBox;        // page box is `sideBox`, not `pageBox`. `vectors` are in pageBox's frame only. 0 blocks
                            // when the page has no such group.
    KPLChar *chars;
    size_t charCount;
    KPLLine *lines;
    size_t lineCount;
    KPLBlock *blocks;
    size_t blockCount;
    KPLVector *vectors;
    size_t vectorCount;
    KPLFont *fonts;
    size_t fontCount;
    KPLError error;      // KPL_OK, or why this page is empty
} KPLPage;

typedef struct KPLDocument KPLDocument;

/// Opens a PDF. On failure returns NULL and, when `error` is non-NULL, sets it.
KPLDocument *kpl_document_open(const char *path, KPLError *error);

/// Number of pages.
size_t kpl_document_page_count(const KPLDocument *document);

/// Reads one page. A page PDFium cannot read comes back empty with `error` set, so one bad page never fails the
/// document. Returns NULL when memory runs out while the page is read or laid out, or while the document's line
/// pitch is estimated first (see kpl_document_line_pitch): never a page emptied or cut short for that, so a caller
/// must fail rather than go on without the page. Free with kpl_page_free.
KPLPage *kpl_document_load_page(KPLDocument *document, size_t pageIndex);

/// The ratio of line pitch to font size that this document uses inside a paragraph, estimated from a sample of its
/// pages. Line and block building uses it on pages that have too few lines to measure their own. 0 when it cannot be
/// told, and when memory runs out (an estimate that ran out is not kept: the next call estimates again).
float kpl_document_line_pitch(KPLDocument *document);

void kpl_document_close(KPLDocument *document);
void kpl_page_free(KPLPage *page);

/// Builds `lines` and `blocks` for a page whose `chars`, `vectors` and `pageBox` are filled in, as for a page read
/// unturned. Called (in its turned-page form) by kpl_document_load_page; exposed so tests can run it over made-up
/// characters. `documentPitch` is the in-paragraph pitch ratio to fall back on (0 for "unknown"). Returns KPL_OK or
/// KPL_ERR_MEMORY.
KPLError kpl_build_layout(KPLPage *page, float documentPitch);

/// Appends a character to a page that is being filled by hand (tests only). Returns KPL_OK or KPL_ERR_MEMORY.
KPLError kpl_page_append_char(KPLPage *page, const KPLChar *ch);

/// True for space, tab, CR, LF and no-break space.
int kpl_is_whitespace(uint32_t code);

/// True for a strong right-to-left letter (Hebrew, Arabic and their presentation forms). Arabic-Indic digits are
/// not: numbers run left to right inside right-to-left text.
int kpl_is_strong_rtl(uint32_t code);

/// True for characters of scripts written without spaces between words (Han, Hiragana, Katakana, Bopomofo, CJK
/// punctuation, fullwidth and halfwidth forms). No space is ever inserted between two of them. Hangul is not one:
/// Korean spaces its words, so its gaps are measured like any other script's.
int kpl_is_unspaced_cjk(uint32_t code);

#ifdef __cplusplus
}
#endif

#endif
