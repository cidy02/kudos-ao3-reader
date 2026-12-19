// Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.
//
// Kudos's paragraph rules over KudosPDFLayout's model. Every threshold is the one Kudos's converter has always used
// (page measure p90, 0.55/0.90 verse test, 6.5%/8% margin bands, 4 pt rules, 2.2x paragraph-gap breaks, 1.12x
// heading test); only the layer underneath changed.

#include "KudosPDFParagraphs.h"

#include <float.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

const char *const KPPSceneBreakMarker = "* * *";

// MARK: - Allocation

#ifdef KPP_TESTING
// Tests only: Tests/pdf-layout builds its unit tests with KPP_TESTING defined, so they can make any one allocation
// fail, in this file or in KudosPDFLayout.c. Both count through kpl_test_allocation_fails (defined in
// KudosPDFLayout.c), which adds one to kpp_test_allocations and fails the allocation that brings it to
// kpp_test_fail_at (when that is not 0). kpp_test_run_steps counts the steps kpp_spaced_run_length takes.
extern size_t kpp_test_run_steps;
int kpl_test_allocation_fails(void);
size_t kpp_test_run_steps = 0;

static void *kpp_malloc(size_t size) {
    return kpl_test_allocation_fails() ? NULL : malloc(size);
}

static void *kpp_calloc(size_t count, size_t size) {
    return kpl_test_allocation_fails() ? NULL : calloc(count, size);
}

static void *kpp_realloc(void *buffer, size_t size) {
    return kpl_test_allocation_fails() ? NULL : realloc(buffer, size);
}
#else
#define kpp_malloc malloc
#define kpp_calloc calloc
#define kpp_realloc realloc
#endif

// MARK: - Growable buffers

static int kpp_reserve(void **buffer, size_t *capacity, size_t needed, size_t elementSize) {
    if (needed <= *capacity) {
        return 1;
    }
    size_t newCapacity = *capacity == 0 ? 16 : *capacity;
    while (newCapacity < needed) {
        newCapacity *= 2;
    }
    void *grown = kpp_realloc(*buffer, newCapacity * elementSize);
    if (grown == NULL) {
        return 0;
    }
    *buffer = grown;
    *capacity = newCapacity;
    return 1;
}

typedef struct {
    uint16_t *units;
    size_t length;
    size_t capacity;
} KPPText;

typedef struct {
    KPPRange *items;
    size_t count;
    size_t capacity;
} KPPRanges;

typedef struct {
    float *items;
    size_t count;
    size_t capacity;
} KPPFloats;

static int kpp_text_append_unit(KPPText *text, uint16_t unit) {
    if (!kpp_reserve((void **)&text->units, &text->capacity, text->length + 1, sizeof(uint16_t))) {
        return 0;
    }
    text->units[text->length++] = unit;
    return 1;
}

static int kpp_text_append_code(KPPText *text, uint32_t code, size_t *unitsAdded) {
    if (code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF)) {
        code = 0xFFFD;
    }
    if (code <= 0xFFFF) {
        *unitsAdded = 1;
        return kpp_text_append_unit(text, (uint16_t)code);
    }
    uint32_t adjusted = code - 0x10000;
    *unitsAdded = 2;
    return kpp_text_append_unit(text, (uint16_t)(0xD800u + (adjusted >> 10)))
        && kpp_text_append_unit(text, (uint16_t)(0xDC00u + (adjusted & 0x3FFu)));
}

static int kpp_text_append_ascii(KPPText *text, const char *ascii) {
    for (const char *cursor = ascii; *cursor != '\0'; cursor++) {
        if (!kpp_text_append_unit(text, (uint16_t)(unsigned char)*cursor)) {
            return 0;
        }
    }
    return 1;
}

static int kpp_floats_push(KPPFloats *list, float value) {
    if (!kpp_reserve((void **)&list->items, &list->capacity, list->count + 1, sizeof(float))) {
        return 0;
    }
    list->items[list->count++] = value;
    return 1;
}

/// Adds a run, extending the previous one when they touch.
static int kpp_append_range(KPPRanges *ranges, size_t location, size_t length) {
    if (length == 0) {
        return 1;
    }
    if (ranges->count > 0) {
        KPPRange *last = &ranges->items[ranges->count - 1];
        if (last->location + last->length == location) {
            last->length += length;
            return 1;
        }
    }
    if (!kpp_reserve((void **)&ranges->items, &ranges->capacity, ranges->count + 1, sizeof(KPPRange))) {
        return 0;
    }
    ranges->items[ranges->count].location = location;
    ranges->items[ranges->count].length = length;
    ranges->count++;
    return 1;
}

static int kpp_is_whitespace_unit(uint16_t unit) {
    return unit == ' ' || unit == '\t' || unit == '\n' || unit == '\r' || unit == 0x00A0;
}

static int kpp_compare_float(const void *a, const void *b) {
    float x = *(const float *)a;
    float y = *(const float *)b;
    return (x > y) - (x < y);
}

// MARK: - Blocks

static void kpp_block_free_contents(KPPBlock *block) {
    free(block->text);
    free(block->italic);
    free(block->bold);
    memset(block, 0, sizeof(*block));
}

static void kpp_page_free_contents(KPPPage *page) {
    for (size_t index = 0; index < page->count; index++) {
        kpp_block_free_contents(&page->blocks[index]);
    }
    free(page->blocks);
    page->blocks = NULL;
    page->count = 0;
    page->capacity = 0;
}

/// Frees `count` pages and the array that holds them.
static void kpp_pages_free(KPPPage *pages, size_t count) {
    for (size_t pageIndex = 0; pages != NULL && pageIndex < count; pageIndex++) {
        kpp_page_free_contents(&pages[pageIndex]);
    }
    free(pages);
}

void kpp_document_free(KPPDocument *document) {
    if (document == NULL) {
        return;
    }
    kpp_pages_free(document->pages, document->pageCount);
    free(document);
}

/// Merges runs that touch, overlap or are separated by one space (line-join spaces, plain spaces inside a styled
/// phrase), then trims whitespace at each run's ends so a space next to a styled word never ends up inside the run.
static int kpp_normalize_ranges(const KPPText *text, const KPPRanges *raw, KPPRange **outItems, size_t *outCount) {
    *outItems = NULL;
    *outCount = 0;
    size_t textLength = text->length;
    if (raw->count == 0 || textLength == 0) {
        return 1;
    }
    KPPRange *merged = kpp_malloc(raw->count * sizeof(KPPRange));
    if (merged == NULL) {
        return 0;
    }
    size_t mergedCount = 0;
    for (size_t index = 0; index < raw->count; index++) {
        KPPRange range = raw->items[index];
        if (range.location >= textLength || range.length == 0) {
            continue;
        }
        size_t end = range.location + range.length;
        if (end > textLength) {
            end = textLength;
        }
        range.length = end - range.location;
        if (mergedCount > 0) {
            KPPRange *previous = &merged[mergedCount - 1];
            size_t previousEnd = previous->location + previous->length;
            int adjacent = range.location <= previousEnd;
            int singleSpace = 0;
            if (!adjacent && range.location == previousEnd + 1) {
                uint16_t gap = text->units[previousEnd];
                singleSpace = (gap == ' ' || gap == 0x00A0);
            }
            if (adjacent || singleSpace) {
                size_t rangeEnd = range.location + range.length;
                size_t newEnd = previousEnd > rangeEnd ? previousEnd : rangeEnd;
                previous->length = newEnd - previous->location;
                continue;
            }
        }
        merged[mergedCount++] = range;
    }
    size_t keptCount = 0;
    for (size_t index = 0; index < mergedCount; index++) {
        size_t start = merged[index].location;
        size_t end = start + merged[index].length;
        while (start < end && kpp_is_whitespace_unit(text->units[start])) {
            start++;
        }
        while (end > start && kpp_is_whitespace_unit(text->units[end - 1])) {
            end--;
        }
        if (end > start) {
            merged[keptCount].location = start;
            merged[keptCount].length = end - start;
            keptCount++;
        }
    }
    if (keptCount == 0) {
        free(merged);
        return 1;
    }
    *outItems = merged;
    *outCount = keptCount;
    return 1;
}

static int kpp_page_push(KPPPage *page, const KPPBlock *block) {
    if (!kpp_reserve((void **)&page->blocks, &page->capacity, page->count + 1, sizeof(KPPBlock))) {
        return 0;
    }
    page->blocks[page->count++] = *block;
    return 1;
}

static int kpp_page_insert(KPPPage *page, size_t index, const KPPBlock *block) {
    if (!kpp_reserve((void **)&page->blocks, &page->capacity, page->count + 1, sizeof(KPPBlock))) {
        return 0;
    }
    memmove(&page->blocks[index + 1], &page->blocks[index], (page->count - index) * sizeof(KPPBlock));
    page->blocks[index] = *block;
    page->count++;
    return 1;
}

/// Moves `text` and normalized copies of the raw runs into a new block on `page`. `text` is reset.
static int kpp_emit_block(KPPPage *page, KPPText *text, const KPPRanges *italicRaw, const KPPRanges *boldRaw,
                          int isCentered, int isLargerThanBody) {
    KPPBlock block;
    memset(&block, 0, sizeof(block));
    if (!kpp_normalize_ranges(text, italicRaw, &block.italic, &block.italicCount)
        || !kpp_normalize_ranges(text, boldRaw, &block.bold, &block.boldCount)) {
        kpp_block_free_contents(&block);
        return 0;
    }
    block.text = text->units;
    block.length = text->length;
    block.isCentered = isCentered;
    block.isLargerThanBody = isLargerThanBody;
    text->units = NULL;
    text->length = 0;
    text->capacity = 0;
    if (!kpp_page_push(page, &block)) {
        kpp_block_free_contents(&block);
        return 0;
    }
    return 1;
}

static int kpp_make_scene_break(KPPBlock *block) {
    memset(block, 0, sizeof(*block));
    KPPText text = { NULL, 0, 0 };
    if (!kpp_text_append_ascii(&text, KPPSceneBreakMarker)) {
        free(text.units);
        return 0;
    }
    block->text = text.units;
    block->length = text.length;
    return 1;
}

static int kpp_emit_scene_break(KPPPage *page) {
    KPPBlock block;
    if (!kpp_make_scene_break(&block)) {
        return 0;
    }
    if (!kpp_page_push(page, &block)) {
        kpp_block_free_contents(&block);
        return 0;
    }
    return 1;
}

static int kpp_block_is_scene_break(const KPPBlock *block) {
    size_t markerLength = strlen(KPPSceneBreakMarker);
    if (block->length != markerLength) {
        return 0;
    }
    for (size_t index = 0; index < markerLength; index++) {
        if (block->text[index] != (uint16_t)(unsigned char)KPPSceneBreakMarker[index]) {
            return 0;
        }
    }
    return 1;
}

// MARK: - Unicode letters and case

typedef struct {
    uint32_t first;
    uint32_t last;
    uint32_t step;  // 1: every code point from first to last; 2: every other one (first, first + 2, ..., last)
} KPPCodeRun;

typedef struct {
    KPPCodeRun run;
    int32_t delta;  // the lowercase of each code point in the run is that code point plus delta
} KPPLoweringRun;

// BEGIN GENERATED UNICODE TABLES (Tests/pdf-layout/gen_unicode_tables.py from Unicode 15.1.0;
// do not edit by hand: run python3 -I gen_unicode_tables.py --write there).

static const KPPCodeRun kppLetterRuns[643] = {
    {0x41, 0x5A, 1}, {0x61, 0x7A, 1}, {0xAA, 0xAA, 1}, {0xB5, 0xB5, 1}, {0xBA, 0xBA, 1}, {0xC0, 0xD6, 1},
    {0xD8, 0xF6, 1}, {0xF8, 0x2C1, 1}, {0x2C6, 0x2D1, 1}, {0x2E0, 0x2E4, 1}, {0x2EC, 0x2EE, 2}, {0x370, 0x374, 1},
    {0x376, 0x377, 1}, {0x37A, 0x37D, 1}, {0x37F, 0x37F, 1}, {0x386, 0x388, 2}, {0x389, 0x38A, 1}, {0x38C, 0x38E, 2},
    {0x38F, 0x3A1, 1}, {0x3A3, 0x3F5, 1}, {0x3F7, 0x481, 1}, {0x48A, 0x52F, 1}, {0x531, 0x556, 1}, {0x559, 0x559, 1},
    {0x560, 0x588, 1}, {0x5D0, 0x5EA, 1}, {0x5EF, 0x5F2, 1}, {0x620, 0x64A, 1}, {0x66E, 0x66F, 1}, {0x671, 0x6D3, 1},
    {0x6D5, 0x6D5, 1}, {0x6E5, 0x6E6, 1}, {0x6EE, 0x6EF, 1}, {0x6FA, 0x6FC, 1}, {0x6FF, 0x6FF, 1}, {0x710, 0x712, 2},
    {0x713, 0x72F, 1}, {0x74D, 0x7A5, 1}, {0x7B1, 0x7B1, 1}, {0x7CA, 0x7EA, 1}, {0x7F4, 0x7F5, 1}, {0x7FA, 0x7FA, 1},
    {0x800, 0x815, 1}, {0x81A, 0x81A, 1}, {0x824, 0x824, 1}, {0x828, 0x828, 1}, {0x840, 0x858, 1}, {0x860, 0x86A, 1},
    {0x870, 0x887, 1}, {0x889, 0x88E, 1}, {0x8A0, 0x8C9, 1}, {0x904, 0x939, 1}, {0x93D, 0x93D, 1}, {0x950, 0x950, 1},
    {0x958, 0x961, 1}, {0x971, 0x980, 1}, {0x985, 0x98C, 1}, {0x98F, 0x990, 1}, {0x993, 0x9A8, 1}, {0x9AA, 0x9B0, 1},
    {0x9B2, 0x9B2, 1}, {0x9B6, 0x9B9, 1}, {0x9BD, 0x9BD, 1}, {0x9CE, 0x9CE, 1}, {0x9DC, 0x9DD, 1}, {0x9DF, 0x9E1, 1},
    {0x9F0, 0x9F1, 1}, {0x9FC, 0x9FC, 1}, {0xA05, 0xA0A, 1}, {0xA0F, 0xA10, 1}, {0xA13, 0xA28, 1}, {0xA2A, 0xA30, 1},
    {0xA32, 0xA33, 1}, {0xA35, 0xA36, 1}, {0xA38, 0xA39, 1}, {0xA59, 0xA5C, 1}, {0xA5E, 0xA5E, 1}, {0xA72, 0xA74, 1},
    {0xA85, 0xA8D, 1}, {0xA8F, 0xA91, 1}, {0xA93, 0xAA8, 1}, {0xAAA, 0xAB0, 1}, {0xAB2, 0xAB3, 1}, {0xAB5, 0xAB9, 1},
    {0xABD, 0xABD, 1}, {0xAD0, 0xAD0, 1}, {0xAE0, 0xAE1, 1}, {0xAF9, 0xAF9, 1}, {0xB05, 0xB0C, 1}, {0xB0F, 0xB10, 1},
    {0xB13, 0xB28, 1}, {0xB2A, 0xB30, 1}, {0xB32, 0xB33, 1}, {0xB35, 0xB39, 1}, {0xB3D, 0xB3D, 1}, {0xB5C, 0xB5D, 1},
    {0xB5F, 0xB61, 1}, {0xB71, 0xB71, 1}, {0xB83, 0xB85, 2}, {0xB86, 0xB8A, 1}, {0xB8E, 0xB90, 1}, {0xB92, 0xB95, 1},
    {0xB99, 0xB9A, 1}, {0xB9C, 0xB9E, 2}, {0xB9F, 0xB9F, 1}, {0xBA3, 0xBA4, 1}, {0xBA8, 0xBAA, 1}, {0xBAE, 0xBB9, 1},
    {0xBD0, 0xBD0, 1}, {0xC05, 0xC0C, 1}, {0xC0E, 0xC10, 1}, {0xC12, 0xC28, 1}, {0xC2A, 0xC39, 1}, {0xC3D, 0xC3D, 1},
    {0xC58, 0xC5A, 1}, {0xC5D, 0xC5D, 1}, {0xC60, 0xC61, 1}, {0xC80, 0xC80, 1}, {0xC85, 0xC8C, 1}, {0xC8E, 0xC90, 1},
    {0xC92, 0xCA8, 1}, {0xCAA, 0xCB3, 1}, {0xCB5, 0xCB9, 1}, {0xCBD, 0xCBD, 1}, {0xCDD, 0xCDE, 1}, {0xCE0, 0xCE1, 1},
    {0xCF1, 0xCF2, 1}, {0xD04, 0xD0C, 1}, {0xD0E, 0xD10, 1}, {0xD12, 0xD3A, 1}, {0xD3D, 0xD3D, 1}, {0xD4E, 0xD4E, 1},
    {0xD54, 0xD56, 1}, {0xD5F, 0xD61, 1}, {0xD7A, 0xD7F, 1}, {0xD85, 0xD96, 1}, {0xD9A, 0xDB1, 1}, {0xDB3, 0xDBB, 1},
    {0xDBD, 0xDBD, 1}, {0xDC0, 0xDC6, 1}, {0xE01, 0xE30, 1}, {0xE32, 0xE33, 1}, {0xE40, 0xE46, 1}, {0xE81, 0xE82, 1},
    {0xE84, 0xE86, 2}, {0xE87, 0xE8A, 1}, {0xE8C, 0xEA3, 1}, {0xEA5, 0xEA7, 2}, {0xEA8, 0xEB0, 1}, {0xEB2, 0xEB3, 1},
    {0xEBD, 0xEBD, 1}, {0xEC0, 0xEC4, 1}, {0xEC6, 0xEC6, 1}, {0xEDC, 0xEDF, 1}, {0xF00, 0xF00, 1}, {0xF40, 0xF47, 1},
    {0xF49, 0xF6C, 1}, {0xF88, 0xF8C, 1}, {0x1000, 0x102A, 1}, {0x103F, 0x103F, 1}, {0x1050, 0x1055, 1},
    {0x105A, 0x105D, 1}, {0x1061, 0x1061, 1}, {0x1065, 0x1066, 1}, {0x106E, 0x1070, 1}, {0x1075, 0x1081, 1},
    {0x108E, 0x108E, 1}, {0x10A0, 0x10C5, 1}, {0x10C7, 0x10C7, 1}, {0x10CD, 0x10CD, 1}, {0x10D0, 0x10FA, 1},
    {0x10FC, 0x1248, 1}, {0x124A, 0x124D, 1}, {0x1250, 0x1256, 1}, {0x1258, 0x125A, 2}, {0x125B, 0x125D, 1},
    {0x1260, 0x1288, 1}, {0x128A, 0x128D, 1}, {0x1290, 0x12B0, 1}, {0x12B2, 0x12B5, 1}, {0x12B8, 0x12BE, 1},
    {0x12C0, 0x12C2, 2}, {0x12C3, 0x12C5, 1}, {0x12C8, 0x12D6, 1}, {0x12D8, 0x1310, 1}, {0x1312, 0x1315, 1},
    {0x1318, 0x135A, 1}, {0x1380, 0x138F, 1}, {0x13A0, 0x13F5, 1}, {0x13F8, 0x13FD, 1}, {0x1401, 0x166C, 1},
    {0x166F, 0x167F, 1}, {0x1681, 0x169A, 1}, {0x16A0, 0x16EA, 1}, {0x16F1, 0x16F8, 1}, {0x1700, 0x1711, 1},
    {0x171F, 0x1731, 1}, {0x1740, 0x1751, 1}, {0x1760, 0x176C, 1}, {0x176E, 0x1770, 1}, {0x1780, 0x17B3, 1},
    {0x17D7, 0x17D7, 1}, {0x17DC, 0x17DC, 1}, {0x1820, 0x1878, 1}, {0x1880, 0x1884, 1}, {0x1887, 0x18A8, 1},
    {0x18AA, 0x18AA, 1}, {0x18B0, 0x18F5, 1}, {0x1900, 0x191E, 1}, {0x1950, 0x196D, 1}, {0x1970, 0x1974, 1},
    {0x1980, 0x19AB, 1}, {0x19B0, 0x19C9, 1}, {0x1A00, 0x1A16, 1}, {0x1A20, 0x1A54, 1}, {0x1AA7, 0x1AA7, 1},
    {0x1B05, 0x1B33, 1}, {0x1B45, 0x1B4C, 1}, {0x1B83, 0x1BA0, 1}, {0x1BAE, 0x1BAF, 1}, {0x1BBA, 0x1BE5, 1},
    {0x1C00, 0x1C23, 1}, {0x1C4D, 0x1C4F, 1}, {0x1C5A, 0x1C7D, 1}, {0x1C80, 0x1C88, 1}, {0x1C90, 0x1CBA, 1},
    {0x1CBD, 0x1CBF, 1}, {0x1CE9, 0x1CEC, 1}, {0x1CEE, 0x1CF3, 1}, {0x1CF5, 0x1CF6, 1}, {0x1CFA, 0x1CFA, 1},
    {0x1D00, 0x1DBF, 1}, {0x1E00, 0x1F15, 1}, {0x1F18, 0x1F1D, 1}, {0x1F20, 0x1F45, 1}, {0x1F48, 0x1F4D, 1},
    {0x1F50, 0x1F57, 1}, {0x1F59, 0x1F5F, 2}, {0x1F60, 0x1F7D, 1}, {0x1F80, 0x1FB4, 1}, {0x1FB6, 0x1FBC, 1},
    {0x1FBE, 0x1FBE, 1}, {0x1FC2, 0x1FC4, 1}, {0x1FC6, 0x1FCC, 1}, {0x1FD0, 0x1FD3, 1}, {0x1FD6, 0x1FDB, 1},
    {0x1FE0, 0x1FEC, 1}, {0x1FF2, 0x1FF4, 1}, {0x1FF6, 0x1FFC, 1}, {0x2071, 0x2071, 1}, {0x207F, 0x207F, 1},
    {0x2090, 0x209C, 1}, {0x2102, 0x2102, 1}, {0x2107, 0x2107, 1}, {0x210A, 0x2113, 1}, {0x2115, 0x2115, 1},
    {0x2119, 0x211D, 1}, {0x2124, 0x212A, 2}, {0x212B, 0x212D, 1}, {0x212F, 0x2139, 1}, {0x213C, 0x213F, 1},
    {0x2145, 0x2149, 1}, {0x214E, 0x214E, 1}, {0x2183, 0x2184, 1}, {0x2C00, 0x2CE4, 1}, {0x2CEB, 0x2CEE, 1},
    {0x2CF2, 0x2CF3, 1}, {0x2D00, 0x2D25, 1}, {0x2D27, 0x2D27, 1}, {0x2D2D, 0x2D2D, 1}, {0x2D30, 0x2D67, 1},
    {0x2D6F, 0x2D6F, 1}, {0x2D80, 0x2D96, 1}, {0x2DA0, 0x2DA6, 1}, {0x2DA8, 0x2DAE, 1}, {0x2DB0, 0x2DB6, 1},
    {0x2DB8, 0x2DBE, 1}, {0x2DC0, 0x2DC6, 1}, {0x2DC8, 0x2DCE, 1}, {0x2DD0, 0x2DD6, 1}, {0x2DD8, 0x2DDE, 1},
    {0x2E2F, 0x2E2F, 1}, {0x3005, 0x3006, 1}, {0x3031, 0x3035, 1}, {0x303B, 0x303C, 1}, {0x3041, 0x3096, 1},
    {0x309D, 0x309F, 1}, {0x30A1, 0x30FA, 1}, {0x30FC, 0x30FF, 1}, {0x3105, 0x312F, 1}, {0x3131, 0x318E, 1},
    {0x31A0, 0x31BF, 1}, {0x31F0, 0x31FF, 1}, {0x3400, 0x4DBF, 1}, {0x4E00, 0xA48C, 1}, {0xA4D0, 0xA4FD, 1},
    {0xA500, 0xA60C, 1}, {0xA610, 0xA61F, 1}, {0xA62A, 0xA62B, 1}, {0xA640, 0xA66E, 1}, {0xA67F, 0xA69D, 1},
    {0xA6A0, 0xA6E5, 1}, {0xA717, 0xA71F, 1}, {0xA722, 0xA788, 1}, {0xA78B, 0xA7CA, 1}, {0xA7D0, 0xA7D1, 1},
    {0xA7D3, 0xA7D5, 2}, {0xA7D6, 0xA7D9, 1}, {0xA7F2, 0xA801, 1}, {0xA803, 0xA805, 1}, {0xA807, 0xA80A, 1},
    {0xA80C, 0xA822, 1}, {0xA840, 0xA873, 1}, {0xA882, 0xA8B3, 1}, {0xA8F2, 0xA8F7, 1}, {0xA8FB, 0xA8FD, 2},
    {0xA8FE, 0xA8FE, 1}, {0xA90A, 0xA925, 1}, {0xA930, 0xA946, 1}, {0xA960, 0xA97C, 1}, {0xA984, 0xA9B2, 1},
    {0xA9CF, 0xA9CF, 1}, {0xA9E0, 0xA9E4, 1}, {0xA9E6, 0xA9EF, 1}, {0xA9FA, 0xA9FE, 1}, {0xAA00, 0xAA28, 1},
    {0xAA40, 0xAA42, 1}, {0xAA44, 0xAA4B, 1}, {0xAA60, 0xAA76, 1}, {0xAA7A, 0xAA7A, 1}, {0xAA7E, 0xAAAF, 1},
    {0xAAB1, 0xAAB1, 1}, {0xAAB5, 0xAAB6, 1}, {0xAAB9, 0xAABD, 1}, {0xAAC0, 0xAAC2, 2}, {0xAADB, 0xAADD, 1},
    {0xAAE0, 0xAAEA, 1}, {0xAAF2, 0xAAF4, 1}, {0xAB01, 0xAB06, 1}, {0xAB09, 0xAB0E, 1}, {0xAB11, 0xAB16, 1},
    {0xAB20, 0xAB26, 1}, {0xAB28, 0xAB2E, 1}, {0xAB30, 0xAB5A, 1}, {0xAB5C, 0xAB69, 1}, {0xAB70, 0xABE2, 1},
    {0xAC00, 0xD7A3, 1}, {0xD7B0, 0xD7C6, 1}, {0xD7CB, 0xD7FB, 1}, {0xF900, 0xFA6D, 1}, {0xFA70, 0xFAD9, 1},
    {0xFB00, 0xFB06, 1}, {0xFB13, 0xFB17, 1}, {0xFB1D, 0xFB1F, 2}, {0xFB20, 0xFB28, 1}, {0xFB2A, 0xFB36, 1},
    {0xFB38, 0xFB3C, 1}, {0xFB3E, 0xFB40, 2}, {0xFB41, 0xFB43, 2}, {0xFB44, 0xFB46, 2}, {0xFB47, 0xFBB1, 1},
    {0xFBD3, 0xFD3D, 1}, {0xFD50, 0xFD8F, 1}, {0xFD92, 0xFDC7, 1}, {0xFDF0, 0xFDFB, 1}, {0xFE70, 0xFE74, 1},
    {0xFE76, 0xFEFC, 1}, {0xFF21, 0xFF3A, 1}, {0xFF41, 0xFF5A, 1}, {0xFF66, 0xFFBE, 1}, {0xFFC2, 0xFFC7, 1},
    {0xFFCA, 0xFFCF, 1}, {0xFFD2, 0xFFD7, 1}, {0xFFDA, 0xFFDC, 1}, {0x10000, 0x1000B, 1}, {0x1000D, 0x10026, 1},
    {0x10028, 0x1003A, 1}, {0x1003C, 0x1003D, 1}, {0x1003F, 0x1004D, 1}, {0x10050, 0x1005D, 1}, {0x10080, 0x100FA, 1},
    {0x10280, 0x1029C, 1}, {0x102A0, 0x102D0, 1}, {0x10300, 0x1031F, 1}, {0x1032D, 0x10340, 1}, {0x10342, 0x10349, 1},
    {0x10350, 0x10375, 1}, {0x10380, 0x1039D, 1}, {0x103A0, 0x103C3, 1}, {0x103C8, 0x103CF, 1}, {0x10400, 0x1049D, 1},
    {0x104B0, 0x104D3, 1}, {0x104D8, 0x104FB, 1}, {0x10500, 0x10527, 1}, {0x10530, 0x10563, 1}, {0x10570, 0x1057A, 1},
    {0x1057C, 0x1058A, 1}, {0x1058C, 0x10592, 1}, {0x10594, 0x10595, 1}, {0x10597, 0x105A1, 1}, {0x105A3, 0x105B1, 1},
    {0x105B3, 0x105B9, 1}, {0x105BB, 0x105BC, 1}, {0x10600, 0x10736, 1}, {0x10740, 0x10755, 1}, {0x10760, 0x10767, 1},
    {0x10780, 0x10785, 1}, {0x10787, 0x107B0, 1}, {0x107B2, 0x107BA, 1}, {0x10800, 0x10805, 1}, {0x10808, 0x1080A, 2},
    {0x1080B, 0x10835, 1}, {0x10837, 0x10838, 1}, {0x1083C, 0x1083C, 1}, {0x1083F, 0x10855, 1}, {0x10860, 0x10876, 1},
    {0x10880, 0x1089E, 1}, {0x108E0, 0x108F2, 1}, {0x108F4, 0x108F5, 1}, {0x10900, 0x10915, 1}, {0x10920, 0x10939, 1},
    {0x10980, 0x109B7, 1}, {0x109BE, 0x109BF, 1}, {0x10A00, 0x10A00, 1}, {0x10A10, 0x10A13, 1}, {0x10A15, 0x10A17, 1},
    {0x10A19, 0x10A35, 1}, {0x10A60, 0x10A7C, 1}, {0x10A80, 0x10A9C, 1}, {0x10AC0, 0x10AC7, 1}, {0x10AC9, 0x10AE4, 1},
    {0x10B00, 0x10B35, 1}, {0x10B40, 0x10B55, 1}, {0x10B60, 0x10B72, 1}, {0x10B80, 0x10B91, 1}, {0x10C00, 0x10C48, 1},
    {0x10C80, 0x10CB2, 1}, {0x10CC0, 0x10CF2, 1}, {0x10D00, 0x10D23, 1}, {0x10E80, 0x10EA9, 1}, {0x10EB0, 0x10EB1, 1},
    {0x10F00, 0x10F1C, 1}, {0x10F27, 0x10F27, 1}, {0x10F30, 0x10F45, 1}, {0x10F70, 0x10F81, 1}, {0x10FB0, 0x10FC4, 1},
    {0x10FE0, 0x10FF6, 1}, {0x11003, 0x11037, 1}, {0x11071, 0x11072, 1}, {0x11075, 0x11075, 1}, {0x11083, 0x110AF, 1},
    {0x110D0, 0x110E8, 1}, {0x11103, 0x11126, 1}, {0x11144, 0x11144, 1}, {0x11147, 0x11147, 1}, {0x11150, 0x11172, 1},
    {0x11176, 0x11176, 1}, {0x11183, 0x111B2, 1}, {0x111C1, 0x111C4, 1}, {0x111DA, 0x111DC, 2}, {0x11200, 0x11211, 1},
    {0x11213, 0x1122B, 1}, {0x1123F, 0x11240, 1}, {0x11280, 0x11286, 1}, {0x11288, 0x1128A, 2}, {0x1128B, 0x1128D, 1},
    {0x1128F, 0x1129D, 1}, {0x1129F, 0x112A8, 1}, {0x112B0, 0x112DE, 1}, {0x11305, 0x1130C, 1}, {0x1130F, 0x11310, 1},
    {0x11313, 0x11328, 1}, {0x1132A, 0x11330, 1}, {0x11332, 0x11333, 1}, {0x11335, 0x11339, 1}, {0x1133D, 0x1133D, 1},
    {0x11350, 0x11350, 1}, {0x1135D, 0x11361, 1}, {0x11400, 0x11434, 1}, {0x11447, 0x1144A, 1}, {0x1145F, 0x11461, 1},
    {0x11480, 0x114AF, 1}, {0x114C4, 0x114C5, 1}, {0x114C7, 0x114C7, 1}, {0x11580, 0x115AE, 1}, {0x115D8, 0x115DB, 1},
    {0x11600, 0x1162F, 1}, {0x11644, 0x11644, 1}, {0x11680, 0x116AA, 1}, {0x116B8, 0x116B8, 1}, {0x11700, 0x1171A, 1},
    {0x11740, 0x11746, 1}, {0x11800, 0x1182B, 1}, {0x118A0, 0x118DF, 1}, {0x118FF, 0x11906, 1}, {0x11909, 0x11909, 1},
    {0x1190C, 0x11913, 1}, {0x11915, 0x11916, 1}, {0x11918, 0x1192F, 1}, {0x1193F, 0x11941, 2}, {0x119A0, 0x119A7, 1},
    {0x119AA, 0x119D0, 1}, {0x119E1, 0x119E3, 2}, {0x11A00, 0x11A00, 1}, {0x11A0B, 0x11A32, 1}, {0x11A3A, 0x11A3A, 1},
    {0x11A50, 0x11A50, 1}, {0x11A5C, 0x11A89, 1}, {0x11A9D, 0x11A9D, 1}, {0x11AB0, 0x11AF8, 1}, {0x11C00, 0x11C08, 1},
    {0x11C0A, 0x11C2E, 1}, {0x11C40, 0x11C40, 1}, {0x11C72, 0x11C8F, 1}, {0x11D00, 0x11D06, 1}, {0x11D08, 0x11D09, 1},
    {0x11D0B, 0x11D30, 1}, {0x11D46, 0x11D46, 1}, {0x11D60, 0x11D65, 1}, {0x11D67, 0x11D68, 1}, {0x11D6A, 0x11D89, 1},
    {0x11D98, 0x11D98, 1}, {0x11EE0, 0x11EF2, 1}, {0x11F02, 0x11F04, 2}, {0x11F05, 0x11F10, 1}, {0x11F12, 0x11F33, 1},
    {0x11FB0, 0x11FB0, 1}, {0x12000, 0x12399, 1}, {0x12480, 0x12543, 1}, {0x12F90, 0x12FF0, 1}, {0x13000, 0x1342F, 1},
    {0x13441, 0x13446, 1}, {0x14400, 0x14646, 1}, {0x16800, 0x16A38, 1}, {0x16A40, 0x16A5E, 1}, {0x16A70, 0x16ABE, 1},
    {0x16AD0, 0x16AED, 1}, {0x16B00, 0x16B2F, 1}, {0x16B40, 0x16B43, 1}, {0x16B63, 0x16B77, 1}, {0x16B7D, 0x16B8F, 1},
    {0x16E40, 0x16E7F, 1}, {0x16F00, 0x16F4A, 1}, {0x16F50, 0x16F50, 1}, {0x16F93, 0x16F9F, 1}, {0x16FE0, 0x16FE1, 1},
    {0x16FE3, 0x16FE3, 1}, {0x17000, 0x187F7, 1}, {0x18800, 0x18CD5, 1}, {0x18D00, 0x18D08, 1}, {0x1AFF0, 0x1AFF3, 1},
    {0x1AFF5, 0x1AFFB, 1}, {0x1AFFD, 0x1AFFE, 1}, {0x1B000, 0x1B122, 1}, {0x1B132, 0x1B132, 1}, {0x1B150, 0x1B152, 1},
    {0x1B155, 0x1B155, 1}, {0x1B164, 0x1B167, 1}, {0x1B170, 0x1B2FB, 1}, {0x1BC00, 0x1BC6A, 1}, {0x1BC70, 0x1BC7C, 1},
    {0x1BC80, 0x1BC88, 1}, {0x1BC90, 0x1BC99, 1}, {0x1D400, 0x1D454, 1}, {0x1D456, 0x1D49C, 1}, {0x1D49E, 0x1D49F, 1},
    {0x1D4A2, 0x1D4A2, 1}, {0x1D4A5, 0x1D4A6, 1}, {0x1D4A9, 0x1D4AC, 1}, {0x1D4AE, 0x1D4B9, 1}, {0x1D4BB, 0x1D4BD, 2},
    {0x1D4BE, 0x1D4C3, 1}, {0x1D4C5, 0x1D505, 1}, {0x1D507, 0x1D50A, 1}, {0x1D50D, 0x1D514, 1}, {0x1D516, 0x1D51C, 1},
    {0x1D51E, 0x1D539, 1}, {0x1D53B, 0x1D53E, 1}, {0x1D540, 0x1D544, 1}, {0x1D546, 0x1D546, 1}, {0x1D54A, 0x1D550, 1},
    {0x1D552, 0x1D6A5, 1}, {0x1D6A8, 0x1D6C0, 1}, {0x1D6C2, 0x1D6DA, 1}, {0x1D6DC, 0x1D6FA, 1}, {0x1D6FC, 0x1D714, 1},
    {0x1D716, 0x1D734, 1}, {0x1D736, 0x1D74E, 1}, {0x1D750, 0x1D76E, 1}, {0x1D770, 0x1D788, 1}, {0x1D78A, 0x1D7A8, 1},
    {0x1D7AA, 0x1D7C2, 1}, {0x1D7C4, 0x1D7CB, 1}, {0x1DF00, 0x1DF1E, 1}, {0x1DF25, 0x1DF2A, 1}, {0x1E030, 0x1E06D, 1},
    {0x1E100, 0x1E12C, 1}, {0x1E137, 0x1E13D, 1}, {0x1E14E, 0x1E14E, 1}, {0x1E290, 0x1E2AD, 1}, {0x1E2C0, 0x1E2EB, 1},
    {0x1E4D0, 0x1E4EB, 1}, {0x1E7E0, 0x1E7E6, 1}, {0x1E7E8, 0x1E7EB, 1}, {0x1E7ED, 0x1E7EE, 1}, {0x1E7F0, 0x1E7FE, 1},
    {0x1E800, 0x1E8C4, 1}, {0x1E900, 0x1E943, 1}, {0x1E94B, 0x1E94B, 1}, {0x1EE00, 0x1EE03, 1}, {0x1EE05, 0x1EE1F, 1},
    {0x1EE21, 0x1EE22, 1}, {0x1EE24, 0x1EE24, 1}, {0x1EE27, 0x1EE29, 2}, {0x1EE2A, 0x1EE32, 1}, {0x1EE34, 0x1EE37, 1},
    {0x1EE39, 0x1EE3B, 2}, {0x1EE42, 0x1EE42, 1}, {0x1EE47, 0x1EE4D, 2}, {0x1EE4E, 0x1EE4F, 1}, {0x1EE51, 0x1EE52, 1},
    {0x1EE54, 0x1EE54, 1}, {0x1EE57, 0x1EE61, 2}, {0x1EE62, 0x1EE64, 2}, {0x1EE67, 0x1EE6A, 1}, {0x1EE6C, 0x1EE72, 1},
    {0x1EE74, 0x1EE77, 1}, {0x1EE79, 0x1EE7C, 1}, {0x1EE7E, 0x1EE80, 2}, {0x1EE81, 0x1EE89, 1}, {0x1EE8B, 0x1EE9B, 1},
    {0x1EEA1, 0x1EEA3, 1}, {0x1EEA5, 0x1EEA9, 1}, {0x1EEAB, 0x1EEBB, 1}, {0x20000, 0x2A6DF, 1}, {0x2A700, 0x2B739, 1},
    {0x2B740, 0x2B81D, 1}, {0x2B820, 0x2CEA1, 1}, {0x2CEB0, 0x2EBE0, 1}, {0x2EBF0, 0x2EE5D, 1}, {0x2F800, 0x2FA1D, 1},
    {0x30000, 0x3134A, 1}, {0x31350, 0x323AF, 1},
};

static const KPPCodeRun kppLowercaseRuns[175] = {
    {0x61, 0x7A, 1}, {0xB5, 0xB5, 1}, {0xDF, 0xF6, 1}, {0xF8, 0xFF, 1}, {0x101, 0x137, 2}, {0x138, 0x148, 2},
    {0x149, 0x177, 2}, {0x17A, 0x17E, 2}, {0x17F, 0x180, 1}, {0x183, 0x185, 2}, {0x188, 0x188, 1}, {0x18C, 0x18D, 1},
    {0x192, 0x192, 1}, {0x195, 0x195, 1}, {0x199, 0x19B, 1}, {0x19E, 0x19E, 1}, {0x1A1, 0x1A5, 2}, {0x1A8, 0x1AA, 2},
    {0x1AB, 0x1AD, 2}, {0x1B0, 0x1B0, 1}, {0x1B4, 0x1B6, 2}, {0x1B9, 0x1BA, 1}, {0x1BD, 0x1BF, 1}, {0x1C6, 0x1C6, 1},
    {0x1C9, 0x1C9, 1}, {0x1CC, 0x1DC, 2}, {0x1DD, 0x1EF, 2}, {0x1F0, 0x1F0, 1}, {0x1F3, 0x1F5, 2}, {0x1F9, 0x233, 2},
    {0x234, 0x239, 1}, {0x23C, 0x23C, 1}, {0x23F, 0x240, 1}, {0x242, 0x242, 1}, {0x247, 0x24F, 2}, {0x250, 0x293, 1},
    {0x295, 0x2AF, 1}, {0x371, 0x373, 2}, {0x377, 0x377, 1}, {0x37B, 0x37D, 1}, {0x390, 0x390, 1}, {0x3AC, 0x3CE, 1},
    {0x3D0, 0x3D1, 1}, {0x3D5, 0x3D7, 1}, {0x3D9, 0x3EF, 2}, {0x3F0, 0x3F3, 1}, {0x3F5, 0x3F5, 1}, {0x3F8, 0x3F8, 1},
    {0x3FB, 0x3FC, 1}, {0x430, 0x45F, 1}, {0x461, 0x481, 2}, {0x48B, 0x4BF, 2}, {0x4C2, 0x4CE, 2}, {0x4CF, 0x52F, 2},
    {0x560, 0x588, 1}, {0x10D0, 0x10FA, 1}, {0x10FD, 0x10FF, 1}, {0x13F8, 0x13FD, 1}, {0x1C80, 0x1C88, 1},
    {0x1D00, 0x1D2B, 1}, {0x1D6B, 0x1D77, 1}, {0x1D79, 0x1D9A, 1}, {0x1E01, 0x1E95, 2}, {0x1E96, 0x1E9D, 1},
    {0x1E9F, 0x1EFF, 2}, {0x1F00, 0x1F07, 1}, {0x1F10, 0x1F15, 1}, {0x1F20, 0x1F27, 1}, {0x1F30, 0x1F37, 1},
    {0x1F40, 0x1F45, 1}, {0x1F50, 0x1F57, 1}, {0x1F60, 0x1F67, 1}, {0x1F70, 0x1F7D, 1}, {0x1F80, 0x1F87, 1},
    {0x1F90, 0x1F97, 1}, {0x1FA0, 0x1FA7, 1}, {0x1FB0, 0x1FB4, 1}, {0x1FB6, 0x1FB7, 1}, {0x1FBE, 0x1FBE, 1},
    {0x1FC2, 0x1FC4, 1}, {0x1FC6, 0x1FC7, 1}, {0x1FD0, 0x1FD3, 1}, {0x1FD6, 0x1FD7, 1}, {0x1FE0, 0x1FE7, 1},
    {0x1FF2, 0x1FF4, 1}, {0x1FF6, 0x1FF7, 1}, {0x210A, 0x210A, 1}, {0x210E, 0x210F, 1}, {0x2113, 0x2113, 1},
    {0x212F, 0x212F, 1}, {0x2134, 0x2134, 1}, {0x2139, 0x2139, 1}, {0x213C, 0x213D, 1}, {0x2146, 0x2149, 1},
    {0x214E, 0x214E, 1}, {0x2184, 0x2184, 1}, {0x2C30, 0x2C5F, 1}, {0x2C61, 0x2C61, 1}, {0x2C65, 0x2C66, 1},
    {0x2C68, 0x2C6C, 2}, {0x2C71, 0x2C73, 2}, {0x2C74, 0x2C76, 2}, {0x2C77, 0x2C7B, 1}, {0x2C81, 0x2CE3, 2},
    {0x2CE4, 0x2CE4, 1}, {0x2CEC, 0x2CEE, 2}, {0x2CF3, 0x2CF3, 1}, {0x2D00, 0x2D25, 1}, {0x2D27, 0x2D27, 1},
    {0x2D2D, 0x2D2D, 1}, {0xA641, 0xA66D, 2}, {0xA681, 0xA69B, 2}, {0xA723, 0xA72F, 2}, {0xA730, 0xA731, 1},
    {0xA733, 0xA771, 2}, {0xA772, 0xA778, 1}, {0xA77A, 0xA77C, 2}, {0xA77F, 0xA787, 2}, {0xA78C, 0xA78E, 2},
    {0xA791, 0xA793, 2}, {0xA794, 0xA795, 1}, {0xA797, 0xA7A9, 2}, {0xA7AF, 0xA7AF, 1}, {0xA7B5, 0xA7C3, 2},
    {0xA7C8, 0xA7CA, 2}, {0xA7D1, 0xA7D9, 2}, {0xA7F6, 0xA7F6, 1}, {0xA7FA, 0xA7FA, 1}, {0xAB30, 0xAB5A, 1},
    {0xAB60, 0xAB68, 1}, {0xAB70, 0xABBF, 1}, {0xFB00, 0xFB06, 1}, {0xFB13, 0xFB17, 1}, {0xFF41, 0xFF5A, 1},
    {0x10428, 0x1044F, 1}, {0x104D8, 0x104FB, 1}, {0x10597, 0x105A1, 1}, {0x105A3, 0x105B1, 1}, {0x105B3, 0x105B9, 1},
    {0x105BB, 0x105BC, 1}, {0x10CC0, 0x10CF2, 1}, {0x118C0, 0x118DF, 1}, {0x16E60, 0x16E7F, 1}, {0x1D41A, 0x1D433, 1},
    {0x1D44E, 0x1D454, 1}, {0x1D456, 0x1D467, 1}, {0x1D482, 0x1D49B, 1}, {0x1D4B6, 0x1D4B9, 1}, {0x1D4BB, 0x1D4BD, 2},
    {0x1D4BE, 0x1D4C3, 1}, {0x1D4C5, 0x1D4CF, 1}, {0x1D4EA, 0x1D503, 1}, {0x1D51E, 0x1D537, 1}, {0x1D552, 0x1D56B, 1},
    {0x1D586, 0x1D59F, 1}, {0x1D5BA, 0x1D5D3, 1}, {0x1D5EE, 0x1D607, 1}, {0x1D622, 0x1D63B, 1}, {0x1D656, 0x1D66F, 1},
    {0x1D68A, 0x1D6A5, 1}, {0x1D6C2, 0x1D6DA, 1}, {0x1D6DC, 0x1D6E1, 1}, {0x1D6FC, 0x1D714, 1}, {0x1D716, 0x1D71B, 1},
    {0x1D736, 0x1D74E, 1}, {0x1D750, 0x1D755, 1}, {0x1D770, 0x1D788, 1}, {0x1D78A, 0x1D78F, 1}, {0x1D7AA, 0x1D7C2, 1},
    {0x1D7C4, 0x1D7C9, 1}, {0x1D7CB, 0x1D7CB, 1}, {0x1DF00, 0x1DF09, 1}, {0x1DF0B, 0x1DF1E, 1}, {0x1DF25, 0x1DF2A, 1},
    {0x1E922, 0x1E943, 1},
};

static const KPPCodeRun kppUppercaseRuns[164] = {
    {0x41, 0x5A, 1}, {0xC0, 0xD6, 1}, {0xD8, 0xDE, 1}, {0x100, 0x136, 2}, {0x139, 0x147, 2}, {0x14A, 0x178, 2},
    {0x179, 0x17D, 2}, {0x181, 0x182, 1}, {0x184, 0x186, 2}, {0x187, 0x189, 2}, {0x18A, 0x18B, 1}, {0x18E, 0x191, 1},
    {0x193, 0x194, 1}, {0x196, 0x198, 1}, {0x19C, 0x19D, 1}, {0x19F, 0x1A0, 1}, {0x1A2, 0x1A6, 2}, {0x1A7, 0x1A9, 2},
    {0x1AC, 0x1AE, 2}, {0x1AF, 0x1B1, 2}, {0x1B2, 0x1B3, 1}, {0x1B5, 0x1B7, 2}, {0x1B8, 0x1B8, 1}, {0x1BC, 0x1BC, 1},
    {0x1C4, 0x1C5, 1}, {0x1C7, 0x1C8, 1}, {0x1CA, 0x1CB, 1}, {0x1CD, 0x1DB, 2}, {0x1DE, 0x1EE, 2}, {0x1F1, 0x1F2, 1},
    {0x1F4, 0x1F6, 2}, {0x1F7, 0x1F8, 1}, {0x1FA, 0x232, 2}, {0x23A, 0x23B, 1}, {0x23D, 0x23E, 1}, {0x241, 0x243, 2},
    {0x244, 0x246, 1}, {0x248, 0x24E, 2}, {0x370, 0x372, 2}, {0x376, 0x376, 1}, {0x37F, 0x37F, 1}, {0x386, 0x388, 2},
    {0x389, 0x38A, 1}, {0x38C, 0x38E, 2}, {0x38F, 0x391, 2}, {0x392, 0x3A1, 1}, {0x3A3, 0x3AB, 1}, {0x3CF, 0x3CF, 1},
    {0x3D2, 0x3D4, 1}, {0x3D8, 0x3EE, 2}, {0x3F4, 0x3F4, 1}, {0x3F7, 0x3F9, 2}, {0x3FA, 0x3FA, 1}, {0x3FD, 0x42F, 1},
    {0x460, 0x480, 2}, {0x48A, 0x4C0, 2}, {0x4C1, 0x4CD, 2}, {0x4D0, 0x52E, 2}, {0x531, 0x556, 1}, {0x10A0, 0x10C5, 1},
    {0x10C7, 0x10C7, 1}, {0x10CD, 0x10CD, 1}, {0x13A0, 0x13F5, 1}, {0x1C90, 0x1CBA, 1}, {0x1CBD, 0x1CBF, 1},
    {0x1E00, 0x1E94, 2}, {0x1E9E, 0x1EFE, 2}, {0x1F08, 0x1F0F, 1}, {0x1F18, 0x1F1D, 1}, {0x1F28, 0x1F2F, 1},
    {0x1F38, 0x1F3F, 1}, {0x1F48, 0x1F4D, 1}, {0x1F59, 0x1F5F, 2}, {0x1F68, 0x1F6F, 1}, {0x1F88, 0x1F8F, 1},
    {0x1F98, 0x1F9F, 1}, {0x1FA8, 0x1FAF, 1}, {0x1FB8, 0x1FBC, 1}, {0x1FC8, 0x1FCC, 1}, {0x1FD8, 0x1FDB, 1},
    {0x1FE8, 0x1FEC, 1}, {0x1FF8, 0x1FFC, 1}, {0x2102, 0x2102, 1}, {0x2107, 0x2107, 1}, {0x210B, 0x210D, 1},
    {0x2110, 0x2112, 1}, {0x2115, 0x2115, 1}, {0x2119, 0x211D, 1}, {0x2124, 0x212A, 2}, {0x212B, 0x212D, 1},
    {0x2130, 0x2133, 1}, {0x213E, 0x213F, 1}, {0x2145, 0x2145, 1}, {0x2183, 0x2183, 1}, {0x2C00, 0x2C2F, 1},
    {0x2C60, 0x2C62, 2}, {0x2C63, 0x2C64, 1}, {0x2C67, 0x2C6D, 2}, {0x2C6E, 0x2C70, 1}, {0x2C72, 0x2C72, 1},
    {0x2C75, 0x2C75, 1}, {0x2C7E, 0x2C80, 1}, {0x2C82, 0x2CE2, 2}, {0x2CEB, 0x2CED, 2}, {0x2CF2, 0x2CF2, 1},
    {0xA640, 0xA66C, 2}, {0xA680, 0xA69A, 2}, {0xA722, 0xA72E, 2}, {0xA732, 0xA76E, 2}, {0xA779, 0xA77D, 2},
    {0xA77E, 0xA786, 2}, {0xA78B, 0xA78D, 2}, {0xA790, 0xA792, 2}, {0xA796, 0xA7AA, 2}, {0xA7AB, 0xA7AE, 1},
    {0xA7B0, 0xA7B4, 1}, {0xA7B6, 0xA7C4, 2}, {0xA7C5, 0xA7C7, 1}, {0xA7C9, 0xA7C9, 1}, {0xA7D0, 0xA7D0, 1},
    {0xA7D6, 0xA7D8, 2}, {0xA7F5, 0xA7F5, 1}, {0xFF21, 0xFF3A, 1}, {0x10400, 0x10427, 1}, {0x104B0, 0x104D3, 1},
    {0x10570, 0x1057A, 1}, {0x1057C, 0x1058A, 1}, {0x1058C, 0x10592, 1}, {0x10594, 0x10595, 1}, {0x10C80, 0x10CB2, 1},
    {0x118A0, 0x118BF, 1}, {0x16E40, 0x16E5F, 1}, {0x1D400, 0x1D419, 1}, {0x1D434, 0x1D44D, 1}, {0x1D468, 0x1D481, 1},
    {0x1D49C, 0x1D49E, 2}, {0x1D49F, 0x1D49F, 1}, {0x1D4A2, 0x1D4A2, 1}, {0x1D4A5, 0x1D4A6, 1}, {0x1D4A9, 0x1D4AC, 1},
    {0x1D4AE, 0x1D4B5, 1}, {0x1D4D0, 0x1D4E9, 1}, {0x1D504, 0x1D505, 1}, {0x1D507, 0x1D50A, 1}, {0x1D50D, 0x1D514, 1},
    {0x1D516, 0x1D51C, 1}, {0x1D538, 0x1D539, 1}, {0x1D53B, 0x1D53E, 1}, {0x1D540, 0x1D544, 1}, {0x1D546, 0x1D546, 1},
    {0x1D54A, 0x1D550, 1}, {0x1D56C, 0x1D585, 1}, {0x1D5A0, 0x1D5B9, 1}, {0x1D5D4, 0x1D5ED, 1}, {0x1D608, 0x1D621, 1},
    {0x1D63C, 0x1D655, 1}, {0x1D670, 0x1D689, 1}, {0x1D6A8, 0x1D6C0, 1}, {0x1D6E2, 0x1D6FA, 1}, {0x1D71C, 0x1D734, 1},
    {0x1D756, 0x1D76E, 1}, {0x1D790, 0x1D7A8, 1}, {0x1D7CA, 0x1D7CA, 1}, {0x1E900, 0x1E921, 1},
};

static const KPPLoweringRun kppLoweringRuns[178] = {
    {{0x41, 0x5A, 1}, 32}, {{0xC0, 0xD6, 1}, 32}, {{0xD8, 0xDE, 1}, 32}, {{0x100, 0x12E, 2}, 1}, {{0x132, 0x136, 2}, 1},
    {{0x139, 0x147, 2}, 1}, {{0x14A, 0x176, 2}, 1}, {{0x178, 0x178, 1}, -121}, {{0x179, 0x17D, 2}, 1},
    {{0x181, 0x181, 1}, 210}, {{0x182, 0x184, 2}, 1}, {{0x186, 0x186, 1}, 206}, {{0x187, 0x187, 1}, 1},
    {{0x189, 0x18A, 1}, 205}, {{0x18B, 0x18B, 1}, 1}, {{0x18E, 0x18E, 1}, 79}, {{0x18F, 0x18F, 1}, 202},
    {{0x190, 0x190, 1}, 203}, {{0x191, 0x191, 1}, 1}, {{0x193, 0x193, 1}, 205}, {{0x194, 0x194, 1}, 207},
    {{0x196, 0x196, 1}, 211}, {{0x197, 0x197, 1}, 209}, {{0x198, 0x198, 1}, 1}, {{0x19C, 0x19C, 1}, 211},
    {{0x19D, 0x19D, 1}, 213}, {{0x19F, 0x19F, 1}, 214}, {{0x1A0, 0x1A4, 2}, 1}, {{0x1A6, 0x1A6, 1}, 218},
    {{0x1A7, 0x1A7, 1}, 1}, {{0x1A9, 0x1A9, 1}, 218}, {{0x1AC, 0x1AC, 1}, 1}, {{0x1AE, 0x1AE, 1}, 218},
    {{0x1AF, 0x1AF, 1}, 1}, {{0x1B1, 0x1B2, 1}, 217}, {{0x1B3, 0x1B5, 2}, 1}, {{0x1B7, 0x1B7, 1}, 219},
    {{0x1B8, 0x1B8, 1}, 1}, {{0x1BC, 0x1BC, 1}, 1}, {{0x1C4, 0x1C4, 1}, 2}, {{0x1C5, 0x1C5, 1}, 1},
    {{0x1C7, 0x1C7, 1}, 2}, {{0x1C8, 0x1C8, 1}, 1}, {{0x1CA, 0x1CA, 1}, 2}, {{0x1CB, 0x1DB, 2}, 1},
    {{0x1DE, 0x1EE, 2}, 1}, {{0x1F1, 0x1F1, 1}, 2}, {{0x1F2, 0x1F4, 2}, 1}, {{0x1F6, 0x1F6, 1}, -97},
    {{0x1F7, 0x1F7, 1}, -56}, {{0x1F8, 0x21E, 2}, 1}, {{0x220, 0x220, 1}, -130}, {{0x222, 0x232, 2}, 1},
    {{0x23A, 0x23A, 1}, 10795}, {{0x23B, 0x23B, 1}, 1}, {{0x23D, 0x23D, 1}, -163}, {{0x23E, 0x23E, 1}, 10792},
    {{0x241, 0x241, 1}, 1}, {{0x243, 0x243, 1}, -195}, {{0x244, 0x244, 1}, 69}, {{0x245, 0x245, 1}, 71},
    {{0x246, 0x24E, 2}, 1}, {{0x370, 0x372, 2}, 1}, {{0x376, 0x376, 1}, 1}, {{0x37F, 0x37F, 1}, 116},
    {{0x386, 0x386, 1}, 38}, {{0x388, 0x38A, 1}, 37}, {{0x38C, 0x38C, 1}, 64}, {{0x38E, 0x38F, 1}, 63},
    {{0x391, 0x3A1, 1}, 32}, {{0x3A3, 0x3AB, 1}, 32}, {{0x3CF, 0x3CF, 1}, 8}, {{0x3D8, 0x3EE, 2}, 1},
    {{0x3F4, 0x3F4, 1}, -60}, {{0x3F7, 0x3F7, 1}, 1}, {{0x3F9, 0x3F9, 1}, -7}, {{0x3FA, 0x3FA, 1}, 1},
    {{0x3FD, 0x3FF, 1}, -130}, {{0x400, 0x40F, 1}, 80}, {{0x410, 0x42F, 1}, 32}, {{0x460, 0x480, 2}, 1},
    {{0x48A, 0x4BE, 2}, 1}, {{0x4C0, 0x4C0, 1}, 15}, {{0x4C1, 0x4CD, 2}, 1}, {{0x4D0, 0x52E, 2}, 1},
    {{0x531, 0x556, 1}, 48}, {{0x10A0, 0x10C5, 1}, 7264}, {{0x10C7, 0x10C7, 1}, 7264}, {{0x10CD, 0x10CD, 1}, 7264},
    {{0x13A0, 0x13EF, 1}, 38864}, {{0x13F0, 0x13F5, 1}, 8}, {{0x1C90, 0x1CBA, 1}, -3008}, {{0x1CBD, 0x1CBF, 1}, -3008},
    {{0x1E00, 0x1E94, 2}, 1}, {{0x1E9E, 0x1E9E, 1}, -7615}, {{0x1EA0, 0x1EFE, 2}, 1}, {{0x1F08, 0x1F0F, 1}, -8},
    {{0x1F18, 0x1F1D, 1}, -8}, {{0x1F28, 0x1F2F, 1}, -8}, {{0x1F38, 0x1F3F, 1}, -8}, {{0x1F48, 0x1F4D, 1}, -8},
    {{0x1F59, 0x1F5F, 2}, -8}, {{0x1F68, 0x1F6F, 1}, -8}, {{0x1F88, 0x1F8F, 1}, -8}, {{0x1F98, 0x1F9F, 1}, -8},
    {{0x1FA8, 0x1FAF, 1}, -8}, {{0x1FB8, 0x1FB9, 1}, -8}, {{0x1FBA, 0x1FBB, 1}, -74}, {{0x1FBC, 0x1FBC, 1}, -9},
    {{0x1FC8, 0x1FCB, 1}, -86}, {{0x1FCC, 0x1FCC, 1}, -9}, {{0x1FD8, 0x1FD9, 1}, -8}, {{0x1FDA, 0x1FDB, 1}, -100},
    {{0x1FE8, 0x1FE9, 1}, -8}, {{0x1FEA, 0x1FEB, 1}, -112}, {{0x1FEC, 0x1FEC, 1}, -7}, {{0x1FF8, 0x1FF9, 1}, -128},
    {{0x1FFA, 0x1FFB, 1}, -126}, {{0x1FFC, 0x1FFC, 1}, -9}, {{0x2126, 0x2126, 1}, -7517}, {{0x212B, 0x212B, 1}, -8262},
    {{0x2132, 0x2132, 1}, 28}, {{0x2183, 0x2183, 1}, 1}, {{0x2C00, 0x2C2F, 1}, 48}, {{0x2C60, 0x2C60, 1}, 1},
    {{0x2C62, 0x2C62, 1}, -10743}, {{0x2C63, 0x2C63, 1}, -3814}, {{0x2C64, 0x2C64, 1}, -10727},
    {{0x2C67, 0x2C6B, 2}, 1}, {{0x2C6D, 0x2C6D, 1}, -10780}, {{0x2C6E, 0x2C6E, 1}, -10749},
    {{0x2C6F, 0x2C6F, 1}, -10783}, {{0x2C70, 0x2C70, 1}, -10782}, {{0x2C72, 0x2C72, 1}, 1}, {{0x2C75, 0x2C75, 1}, 1},
    {{0x2C7E, 0x2C7F, 1}, -10815}, {{0x2C80, 0x2CE2, 2}, 1}, {{0x2CEB, 0x2CED, 2}, 1}, {{0x2CF2, 0x2CF2, 1}, 1},
    {{0xA640, 0xA66C, 2}, 1}, {{0xA680, 0xA69A, 2}, 1}, {{0xA722, 0xA72E, 2}, 1}, {{0xA732, 0xA76E, 2}, 1},
    {{0xA779, 0xA77B, 2}, 1}, {{0xA77D, 0xA77D, 1}, -35332}, {{0xA77E, 0xA786, 2}, 1}, {{0xA78B, 0xA78B, 1}, 1},
    {{0xA78D, 0xA78D, 1}, -42280}, {{0xA790, 0xA792, 2}, 1}, {{0xA796, 0xA7A8, 2}, 1}, {{0xA7AA, 0xA7AA, 1}, -42308},
    {{0xA7AB, 0xA7AB, 1}, -42319}, {{0xA7AC, 0xA7AC, 1}, -42315}, {{0xA7AD, 0xA7AD, 1}, -42305},
    {{0xA7AE, 0xA7AE, 1}, -42308}, {{0xA7B0, 0xA7B0, 1}, -42258}, {{0xA7B1, 0xA7B1, 1}, -42282},
    {{0xA7B2, 0xA7B2, 1}, -42261}, {{0xA7B3, 0xA7B3, 1}, 928}, {{0xA7B4, 0xA7C2, 2}, 1}, {{0xA7C4, 0xA7C4, 1}, -48},
    {{0xA7C5, 0xA7C5, 1}, -42307}, {{0xA7C6, 0xA7C6, 1}, -35384}, {{0xA7C7, 0xA7C9, 2}, 1}, {{0xA7D0, 0xA7D0, 1}, 1},
    {{0xA7D6, 0xA7D8, 2}, 1}, {{0xA7F5, 0xA7F5, 1}, 1}, {{0xFF21, 0xFF3A, 1}, 32}, {{0x10400, 0x10427, 1}, 40},
    {{0x104B0, 0x104D3, 1}, 40}, {{0x10570, 0x1057A, 1}, 39}, {{0x1057C, 0x1058A, 1}, 39}, {{0x1058C, 0x10592, 1}, 39},
    {{0x10594, 0x10595, 1}, 39}, {{0x10C80, 0x10CB2, 1}, 64}, {{0x118A0, 0x118BF, 1}, 32}, {{0x16E40, 0x16E5F, 1}, 32},
    {{0x1E900, 0x1E921, 1}, 34},
};

// END GENERATED UNICODE TABLES

/// Index of the run that holds `code` among `count` runs `size` bytes apart, each starting with a KPPCodeRun, sorted
/// and not overlapping (the generated tables above), or `count` when none holds it.
static size_t kpp_run_index(const void *runs, size_t count, size_t size, uint32_t code) {
    const unsigned char *bytes = (const unsigned char *)runs;
    size_t low = 0;
    size_t high = count;
    while (low < high) {
        size_t middle = low + (high - low) / 2;
        const KPPCodeRun *run = (const KPPCodeRun *)(const void *)(bytes + middle * size);
        if (code < run->first) {
            high = middle;
        } else if (code > run->last) {
            low = middle + 1;
        } else {
            return (code - run->first) % run->step == 0 ? middle : count;
        }
    }
    return count;
}

#define KPP_IN_RUNS(table, code) \
    (kpp_run_index((table), sizeof(table) / sizeof((table)[0]), sizeof((table)[0]), (code)) \
     < sizeof(table) / sizeof((table)[0]))

/// A letter of any script (Unicode general category L).
static int kpp_is_letter_code(uint32_t code) {
    if (code < 0x80) {
        return (code >= 'a' && code <= 'z') || (code >= 'A' && code <= 'Z');
    }
    return KPP_IN_RUNS(kppLetterRuns, code);
}

/// A small letter of any cased script (Unicode general category Ll).
static int kpp_is_lowercase_code(uint32_t code) {
    if (code < 0x80) {
        return code >= 'a' && code <= 'z';
    }
    return KPP_IN_RUNS(kppLowercaseRuns, code);
}

/// A capital of any cased script (Unicode general category Lu or Lt).
static int kpp_is_uppercase_code(uint32_t code) {
    if (code < 0x80) {
        return code >= 'A' && code <= 'Z';
    }
    return KPP_IN_RUNS(kppUppercaseRuns, code);
}

/// The lowercase of a capital, for matching letters without regard to case; any other code point is itself. Only a
/// basic Latin capital lowers to a basic Latin letter, so English word lists match nothing else.
static uint32_t kpp_lower_code(uint32_t code) {
    if (code < 0x80) {
        return code >= 'A' && code <= 'Z' ? code + ('a' - 'A') : code;
    }
    size_t count = sizeof(kppLoweringRuns) / sizeof(kppLoweringRuns[0]);
    size_t index = kpp_run_index(kppLoweringRuns, count, sizeof(kppLoweringRuns[0]), code);
    return index < count ? (uint32_t)((int64_t)code + kppLoweringRuns[index].delta) : code;
}

// MARK: - Line and block predicates

static const KPLChar *kpp_line_chars(const KPLPage *page, const KPLLine *line) {
    return &page->chars[line->firstChar];
}

static int kpp_line_whitespace_only(const KPLPage *page, const KPLLine *line) {
    const KPLChar *chars = kpp_line_chars(page, line);
    for (size_t index = 0; index < line->charCount; index++) {
        if (!kpl_is_whitespace(chars[index].code)) {
            return 0;
        }
    }
    return 1;
}

static int kpp_block_whitespace_only(const KPLPage *page, const KPLBlock *block) {
    for (size_t index = 0; index < block->lineCount; index++) {
        if (!kpp_line_whitespace_only(page, &page->lines[block->firstLine + index])) {
            return 0;
        }
    }
    return 1;
}

static int kpp_block_has_any_char(const KPLPage *page, const KPLBlock *block) {
    for (size_t index = 0; index < block->lineCount; index++) {
        if (page->lines[block->firstLine + index].charCount > 0) {
            return 1;
        }
    }
    return 0;
}

static int kpp_line_ends_with_word_hyphen(const KPLPage *page, const KPLLine *line) {
    const KPLChar *chars = kpp_line_chars(page, line);
    uint32_t previousNonSpace = 0;
    uint32_t lastNonSpace = 0;
    for (size_t index = 0; index < line->charCount; index++) {
        if (!kpl_is_whitespace(chars[index].code)) {
            previousNonSpace = lastNonSpace;
            lastNonSpace = chars[index].code;
        }
    }
    return lastNonSpace == '-' && kpp_is_letter_code(previousNonSpace);
}

static float kpp_first_word_width(const KPLPage *page, const KPLLine *line) {
    if (line == NULL) {
        return 0.0f;
    }
    const KPLChar *chars = kpp_line_chars(page, line);
    int inWord = 0;
    float minX = 0.0f;
    float maxX = 0.0f;
    for (size_t index = 0; index < line->charCount; index++) {
        if (kpl_is_whitespace(chars[index].code)) {
            if (inWord) {
                break;
            }
            continue;
        }
        KPLRect box = chars[index].box;
        if (!inWord) {
            minX = box.x0;
            maxX = box.x1;
            inWord = 1;
        } else {
            if (box.x0 < minX) minX = box.x0;
            if (box.x1 > maxX) maxX = box.x1;
        }
    }
    return inWord ? (maxX - minX) : 0.0f;
}

/// The page's top and bottom margin bands, shared by the header/footer and page-number rules and the layout's
/// running-head rule (see KudosPDFLayout.h) so they agree.
static const float KPPTopMarginBand = KPL_TOP_MARGIN_BAND;
static const float KPPBottomMarginBand = KPL_BOTTOM_MARGIN_BAND;

/// A line that is only a page number (`12`, `- 12 -`, `12.`) in the top or bottom margin band: page chrome. So is
/// one a little higher (within 15% of the page's height from its foot, where a word processor's footer stands when
/// the page margin is wide) when no other text lies below it and a line's height or more of space lies above it. (A
/// lone number that high at the top may be a chapter's number, and stays.)
static int kpp_is_margin_page_number_line(const KPLPage *page, const KPLLine *line) {
    float pageHeight = page->pageBox.y1 - page->pageBox.y0;
    if (pageHeight <= 0.0f) {
        return 0;
    }
    int inTop = line->box.y1 < page->pageBox.y0 + pageHeight * KPPTopMarginBand;
    int inBottom = line->box.y0 > page->pageBox.y1 - pageHeight * KPPBottomMarginBand;
    if (!inTop && !(line->box.y0 > page->pageBox.y1 - pageHeight * 0.15f)) {
        return 0;
    }
    int digits = 0;
    int others = 0;
    const KPLChar *chars = kpp_line_chars(page, line);
    for (size_t index = 0; index < line->charCount; index++) {
        uint32_t c = chars[index].code;
        if (c >= '0' && c <= '9') {
            digits++;
        } else if (c == ' ' || c == '-' || c == '.' || c == 0x2013 || c == 0x2014 || c == 0x00A0) {
            others++;
        } else {
            return 0;
        }
    }
    if (digits < 1 || digits > 4 || others > 6) {
        return 0;
    }
    if (inTop || inBottom) {
        return 1;
    }
    float height = line->box.y1 - line->box.y0;
    for (size_t index = 0; index < page->lineCount; index++) {
        const KPLLine *other = &page->lines[index];
        if (other == line || other->charCount == 0 || kpp_line_whitespace_only(page, other)) {
            continue;
        }
        // (Page space runs downward.) Text below it, or closer above it than a line's height.
        if (other->box.y1 > line->box.y0 - height && other->box.y0 < line->box.y1 + 1.0f) {
            return 0;
        }
        if (other->box.y0 > line->box.y0) {
            return 0;
        }
    }
    return height > 0.0f;
}

/// Every line whitespace or a margin page number: skipped, so a page-number stream drawn ahead of the body cannot
/// pull rules or gaps to the top of the page.
static int kpp_block_skippable(const KPLPage *page, const KPLBlock *block) {
    for (size_t index = 0; index < block->lineCount; index++) {
        const KPLLine *line = &page->lines[block->firstLine + index];
        if (!kpp_line_whitespace_only(page, line) && !kpp_is_margin_page_number_line(page, line)) {
            return 0;
        }
    }
    return 1;
}

/// Typical prose line width (p90), or 65% of the page width on pages where every line is short, written to
/// `*measure`. Returns 0 when memory runs out.
static int kpp_page_line_measure(const KPLPage *page, KPPFloats *scratch, float *measure) {
    float pageWidth = page->pageBox.x1 - page->pageBox.x0;
    *measure = 0.0f;
    if (pageWidth < 1.0f) {
        return 1;
    }
    scratch->count = 0;
    for (size_t blockIndex = 0; blockIndex < page->blockCount; blockIndex++) {
        const KPLBlock *block = &page->blocks[blockIndex];
        if (kpp_block_skippable(page, block)) {
            continue;
        }
        for (size_t index = 0; index < block->lineCount; index++) {
            const KPLLine *line = &page->lines[block->firstLine + index];
            if (kpp_line_whitespace_only(page, line) || kpp_is_margin_page_number_line(page, line)) {
                continue;
            }
            float width = line->box.x1 - line->box.x0;
            if (width > 0.0f && !kpp_floats_push(scratch, width)) {
                return 0;
            }
        }
    }
    *measure = pageWidth * 0.65f;
    if (scratch->count == 0) {
        return 1;
    }
    qsort(scratch->items, scratch->count, sizeof(float), kpp_compare_float);
    float p90 = scratch->items[(size_t)(0.9f * (float)(scratch->count - 1))];
    if (p90 >= pageWidth * 0.45f || p90 > pageWidth * 0.65f) {
        *measure = p90;
    }
    return 1;
}

/// The usual space between the ink boxes of a block's lines (the median between neighbours, the upper one of an
/// even count, so a word set large that pushes one line's box into the next does not set it; negative where tall
/// boxes overlap, as tight leading or a face like FreeSerif makes them), or NAN when the block has fewer than two
/// lines. Blocks longer than 64 lines are measured on their first 64.
static float kpp_block_line_gap(const KPLPage *page, const KPLBlock *block) {
    float gaps[64];
    size_t count = 0;
    const KPLLine *above = NULL;
    for (size_t index = 0; index < block->lineCount && count < 64; index++) {
        const KPLLine *line = &page->lines[block->firstLine + index];
        if (kpp_line_whitespace_only(page, line)) {
            continue;
        }
        if (above != NULL) {
            gaps[count++] = line->box.y0 - above->box.y1;
        }
        above = line;
    }
    if (count == 0) {
        return NAN;
    }
    qsort(gaps, count, sizeof(float), kpp_compare_float);
    return gaps[count / 2];
}

/// The page's usual space between the lines of a paragraph: the median of its blocks' line gaps
/// (kpp_block_line_gap), for a gap between two one-line paragraphs, or NAN when no block has two lines.
static float kpp_page_line_gap(const KPLPage *page) {
    float gaps[64];
    size_t count = 0;
    for (size_t blockIndex = 0; blockIndex < page->blockCount && count < 64; blockIndex++) {
        const KPLBlock *block = &page->blocks[blockIndex];
        if (kpp_block_skippable(page, block)) {
            continue;
        }
        float gap = kpp_block_line_gap(page, block);
        if (!isnan(gap)) {
            gaps[count++] = gap;
        }
    }
    if (count == 0) {
        return NAN;
    }
    for (size_t index = 1; index < count; index++) {  // insertion sort: at most 64
        float value = gaps[index];
        size_t place = index;
        while (place > 0 && gaps[place - 1] > value) {
            gaps[place] = gaps[place - 1];
            place--;
        }
        gaps[place] = value;
    }
    return gaps[count / 2];
}

/// The first-line indent of the page's paragraphs: how far right of the text column's left edge the first line of a
/// paragraph starts whose second line is a full line at that edge (the most common such offset, between half an em
/// and six ems), or -1 when the page has none.
static float kpp_page_first_line_indent(const KPLPage *page, float pageMeasure, float columnLeft) {
    float offsets[64];
    size_t count = 0;
    for (size_t blockIndex = 0; blockIndex < page->blockCount && count < 64; blockIndex++) {
        const KPLBlock *block = &page->blocks[blockIndex];
        if (block->lineCount < 2 || kpp_block_skippable(page, block)) {
            continue;
        }
        const KPLLine *first = &page->lines[block->firstLine];
        const KPLLine *second = &page->lines[block->firstLine + 1];
        float size = first->size > 0.0f ? first->size : 10.0f;
        float offset = first->box.x0 - columnLeft;
        if (fabsf(second->box.x0 - columnLeft) <= 0.5f * size && second->box.x1 - second->box.x0 >= pageMeasure * 0.85f
            && offset >= 0.5f * size && offset <= 6.0f * size) {
            offsets[count++] = offset;
        }
    }
    float best = -1.0f;
    size_t bestVotes = 0;
    for (size_t index = 0; index < count; index++) {
        size_t votes = 0;
        for (size_t other = 0; other < count; other++) {
            votes += fabsf(offsets[other] - offsets[index]) <= 2.0f;
        }
        if (votes > bestVotes) {
            bestVotes = votes;
            best = offsets[index];
        }
    }
    return best;
}

/// Whether `line` starts with an opening quotation mark or a quotation dash: a line of dialogue opens there.
static int kpp_line_opens_speech(const KPLPage *page, const KPLLine *line) {
    const KPLChar *chars = kpp_line_chars(page, line);
    for (size_t index = 0; index < line->charCount; index++) {
        uint32_t code = chars[index].code;
        if (code == ' ' || code == 0x00A0) {
            continue;
        }
        return code == 0x201C || code == 0x2018 || code == 0x00AB || code == 0x2039 || code == 0x201E
            || code == '"' || code == 0x2014 || code == 0x2015;
    }
    return 0;
}

/// Whether `line` ends a sentence: its last mark is . ! ? or an ellipsis, closing quotation marks after it aside.
static int kpp_line_ends_sentence(const KPLPage *page, const KPLLine *line) {
    const KPLChar *chars = kpp_line_chars(page, line);
    size_t end = line->charCount;
    while (end > 0 && (chars[end - 1].code == ' ' || chars[end - 1].code == 0x00A0)) {
        end--;
    }
    while (end > 0) {
        uint32_t code = chars[end - 1].code;
        if (code != 0x201D && code != 0x2019 && code != 0x00BB && code != 0x203A && code != '"' && code != '\'') {
            break;
        }
        end--;
    }
    if (end == 0) {
        return 0;
    }
    uint32_t last = chars[end - 1].code;
    return last == '.' || last == '!' || last == '?' || last == 0x2026;
}

/// Two one-line paragraphs at the page's first-line indent (`indent` from `columnLeft`, -1 for none): the first
/// ends a sentence and the second opens a speech (a run of dialogue, or a line of narration and then one of
/// dialogue). Layout keeps such lines in one block, as it does a quote set in by the indent; a quote's wrapped line
/// seldom ends a sentence just before an opening quotation mark, and if it does the quote gains a paragraph break.
static int kpp_dialogue_lines(const KPLPage *page, const KPLLine *previous, const KPLLine *line, float columnLeft,
                              float indent) {
    if (indent <= 0.0f || previous->rtl || line->rtl) {
        return 0;
    }
    float size = line->size > 0.0f ? line->size : 10.0f;
    return fabsf(previous->box.x0 - columnLeft - indent) <= 0.5f * size
        && fabsf(line->box.x0 - columnLeft - indent) <= 0.5f * size
        && kpp_line_opens_speech(page, line) && kpp_line_ends_sentence(page, previous);
}

/// Body prose, for a scene break of one blank line: lines set at the text column's left edge, one of them as wide as
/// the page's prose; or, where the page's paragraphs open at a first-line indent (`indent`, -1 for none), short
/// paragraphs that start there and go on, if at all, at the left edge or the indent (a line of dialogue, or a run of
/// them). Verse, an inset poem or block quote (also one set in on both sides by just the indent, its lines staying
/// within `columnRight` less the indent and each but the last wrapped past three quarters of that inset measure,
/// unless its lines are a run of dialogue: kpp_dialogue_lines), a short heading and a page number are not.
static int kpp_block_is_body_prose(const KPLPage *page, const KPLBlock *block, float pageMeasure, float columnLeft,
                                   float columnRight, float indent) {
    size_t lines = 0;
    float widest = 0.0f;
    float left = FLT_MAX;
    float size = 0.0f;
    int atParagraphEdges = 1;
    int allAtIndent = 1;        // every line starts at the indent
    int withinInset = 1;        // and ends within the right edge of a block inset by the indent on both sides
    int shortBeforeLast = 0;    // a line before the last ends in the inset's first three quarters: not wrapped
    float insetRight = columnRight - indent;
    float shortRight = insetRight - 0.25f * (insetRight - (columnLeft + indent));
    float previousRight = -FLT_MAX;
    int dialogue = 1;           // each line after the first opens a speech after one that ended (kpp_dialogue_lines)
    const KPLLine *previousLine = NULL;
    for (size_t index = 0; index < block->lineCount; index++) {
        const KPLLine *line = &page->lines[block->firstLine + index];
        if (kpp_line_whitespace_only(page, line) || kpp_is_margin_page_number_line(page, line)) {
            continue;
        }
        dialogue = dialogue
                   && (previousLine == NULL || kpp_dialogue_lines(page, previousLine, line, columnLeft, indent));
        previousLine = line;
        float lineSize = line->size > 0.0f ? line->size : 10.0f;
        float offset = line->box.x0 - columnLeft;
        int atIndent = indent >= 0.0f && fabsf(offset - indent) <= 0.5f * lineSize;
        if (lines == 0 ? !atIndent : !(atIndent || fabsf(offset) <= 0.5f * lineSize)) {
            atParagraphEdges = 0;
        }
        allAtIndent = allAtIndent && atIndent;
        withinInset = withinInset && line->box.x1 <= insetRight + 0.5f * lineSize;
        shortBeforeLast = shortBeforeLast || (lines > 0 && previousRight < shortRight);
        previousRight = line->box.x1;
        lines++;
        widest = fmaxf(widest, line->box.x1 - line->box.x0);
        left = line->box.x0 < left ? line->box.x0 : left;
        size = fmaxf(size, line->size);
    }
    if (lines == 0) {
        return 0;
    }
    if (atParagraphEdges && lines >= 2 && allAtIndent && withinInset && !shortBeforeLast && !dialogue) {
        return 0;  // a block quote set in by the indent on both sides; short lines there are a run of dialogue
    }
    return (widest >= pageMeasure * 0.85f && left <= columnLeft + 0.5f * size) || atParagraphEdges;
}

/// The page's text column: the left and right edges of its full lines (at least 0.85 of the measure), or the page's
/// own edges when it has none. A book page's column sits off centre on the paper, by its binding margin.
static void kpp_page_column(const KPLPage *page, float pageMeasure, float *left, float *right) {
    *left = FLT_MAX;
    *right = -FLT_MAX;
    for (size_t blockIndex = 0; blockIndex < page->blockCount; blockIndex++) {
        const KPLBlock *block = &page->blocks[blockIndex];
        if (kpp_block_skippable(page, block)) {
            continue;
        }
        for (size_t index = 0; index < block->lineCount; index++) {
            const KPLLine *line = &page->lines[block->firstLine + index];
            if (line->box.x1 - line->box.x0 >= pageMeasure * 0.85f) {
                *left = fminf(*left, line->box.x0);
                *right = fmaxf(*right, line->box.x1);
            }
        }
    }
    if (!(*left < *right)) {
        *left = page->pageBox.x0;
        *right = page->pageBox.x1;
    }
}

static int kpp_is_line_centered(const KPLPage *page, const KPLLine *line, float pageMeasure, float columnLeft,
                                float columnRight) {
    float pageWidth = page->pageBox.x1 - page->pageBox.x0;
    if (pageWidth < 1.0f || pageMeasure < 1.0f) {
        return 0;
    }
    float lineWidth = line->box.x1 - line->box.x0;
    if (lineWidth <= 0.0f || lineWidth >= pageMeasure * 0.85f) {
        return 0;
    }
    float leftMargin = line->box.x0 - page->pageBox.x0;
    float rightMargin = page->pageBox.x1 - line->box.x1;
    if (leftMargin <= pageWidth * 0.10f || rightMargin <= pageWidth * 0.10f) {
        return 0;
    }
    // A short line may sit a little off centre on the page (a centring a few points out, an odd page's binding
    // margin); a long one must be centred closely in the text column, since the one-line paragraph after a first-line
    // indent stands roughly mid-page too.
    if (lineWidth < pageMeasure * 0.6f) {
        if (fabsf(leftMargin - rightMargin) > pageWidth * 0.08f) {
            return 0;
        }
    } else if (fabsf((line->box.x0 - columnLeft) - (columnRight - line->box.x1)) > pageWidth * 0.02f) {
        return 0;
    }
    // A line starting just where the page's indented paragraphs start their first lines is one of them.
    for (size_t index = 0; index < page->blockCount; index++) {
        const KPLBlock *block = &page->blocks[index];
        if (block->lineCount < 2) {
            continue;
        }
        const KPLLine *first = &page->lines[block->firstLine];
        const KPLLine *second = &page->lines[block->firstLine + 1];
        if (first != line && fabsf(first->box.x0 - line->box.x0) <= 1.0f
            && first->box.x0 > second->box.x0 + 0.5f * second->size) {
            return 0;
        }
    }
    return 1;
}

/// Keeps a deliberate line break when a non-final line ends well short of the measure and the next line's first
/// word would still have fit on it (verse, lyrics, letters).
static int kpp_should_keep_line_break(const KPLPage *page, const KPLLine *previous, const KPLLine *next, float measure) {
    if (previous == NULL || next == NULL || measure < 1.0f) {
        return 0;
    }
    if (kpp_line_ends_with_word_hyphen(page, previous)) {
        return 0;
    }
    float previousWidth = previous->box.x1 - previous->box.x0;
    if (previousWidth >= measure * 0.55f) {
        return 0;
    }
    float nextWordWidth = kpp_first_word_width(page, next);
    if (previousWidth + nextWordWidth >= measure * 0.90f) {
        return 0;
    }
    return 1;
}

/// Wrapped Chinese or Japanese prose: the line ends and the next starts with a character of a script written
/// without spaces, so the lines join with nothing between them.
static int kpp_lines_join_unspaced(const KPLPage *page, const KPLLine *previous, const KPLLine *next) {
    if (previous == NULL || next == NULL || previous->charCount == 0 || next->charCount == 0) {
        return 0;
    }
    uint32_t last = kpp_line_chars(page, previous)[previous->charCount - 1].code;
    uint32_t first = kpp_line_chars(page, next)[0].code;
    return kpl_is_unspaced_cjk(last) && kpl_is_unspaced_cjk(first);
}

/// Whether the word at the start of `chars` (up to the first space) has a hyphen between two letters in it.
static int kpp_word_is_hyphenated(const KPLChar *chars, size_t count) {
    for (size_t at = 1; at + 1 < count && !kpl_is_whitespace(chars[at].code); at++) {
        if (chars[at].code == '-' && kpp_is_letter_code(chars[at - 1].code) && kpp_is_letter_code(chars[at + 1].code)) {
            return 1;
        }
    }
    return 0;
}

/// Whether a line opening with `chars` starts with "and", "or", "nor" or "to" as a whole word followed by a
/// hyphenated word: after a line-end hyphen, that hyphen is a suspended one ("pre-" then "and post-storm", "first-"
/// then "or second-hand"), which stays with a space after it. The hyphenated word is what tells it from a compound
/// ("face-" then "to-face") or a word broken before "or" or "to" ("col-" then "or", "pho-" then "to").
static int kpp_is_suspended_hyphen(const KPLChar *chars, size_t count) {
    static const char *const words[] = {"and", "or", "nor", "to"};
    for (size_t word = 0; word < sizeof(words) / sizeof(words[0]); word++) {
        size_t length = strlen(words[word]);
        if (count <= length) {
            continue;
        }
        size_t at = 0;
        while (at < length && chars[at].code == (uint32_t)(unsigned char)words[word][at]) {
            at++;
        }
        if (at < length || !kpl_is_whitespace(chars[length].code)) {
            continue;
        }
        while (at < count && kpl_is_whitespace(chars[at].code)) {
            at++;
        }
        if (kpp_word_is_hyphenated(chars + at, count - at)) {
            return 1;
        }
    }
    return 0;
}

/// Whether a line ending with a short word fragment and a hyphen (`before`, `end` characters up to and including the
/// hyphen) is followed by a word that starts with that fragment: a stammer ("I d-" then "don't", "th-" then "that"),
/// whose hyphen stays. The fragment is one to three letters starting a word (after a space, a hyphen or an opening
/// quote), matched without regard to case. A fragment of two or three letters must have no vowel (a, e, i, o, u or
/// y, and only basic Latin letters): a word broken after a syllable that its rest repeats ("mur-" then "mured",
/// "Bar-" then "bara", "co-" then "coon") has one, as every syllable does. In a shout (`shouted`: capitals on both
/// sides) the fragment may hold a vowel, since a shout is spelled out letter by letter ("NO-" then "NOT", "NO-" then
/// "NO!", "WHA-" then "WHAT?", "SO AN-" then "ANGRY"). A word in capitals broken after such a syllable ("FRESH CO-"
/// then "CONUT", "MAMA AND PA-" then "PA'S") looks the same and keeps its hyphen too: a shout spoilt by a lost hyphen
/// reads worse than a broken word that keeps one, and a writer's own hyphen ends a line more often than a
/// typesetter's in the PDFs this reader takes.
static int kpp_is_stutter(const KPLChar *before, size_t end, const KPLChar *after, size_t count, int shouted) {
    if (end < 2 || count == 0) {
        return 0;
    }
    size_t hyphen = end - 1;
    size_t from = hyphen;
    while (from > 0 && hyphen - from < 4 && kpp_is_letter_code(before[from - 1].code)) {
        from--;
    }
    size_t length = hyphen - from;
    if (length == 0 || length > 3 || count <= length) {
        return 0;
    }
    int wordStart = from == 0 || kpl_is_whitespace(before[from - 1].code) || before[from - 1].code == '-'
        || before[from - 1].code == '"' || before[from - 1].code == 0x201C || before[from - 1].code == 0x2018;
    if (!wordStart) {
        return 0;
    }
    for (size_t index = 0; index < length; index++) {
        uint32_t code = kpp_lower_code(before[from + index].code);
        if (length > 1 && !shouted && (code > 'z' || strchr("aeiouy", (int)code) != NULL)) {
            return 0;
        }
        if (code != kpp_lower_code(after[index].code)) {
            return 0;
        }
    }
    return 1;
}

/// Whether a line opening with `chars` starts with a hyphenated word whose first part is a whole word that a
/// compound broken at its own hyphen would carry: a small word ("to", "in", "of", "me", ...; "face-" then
/// "to-face", "mother-" then "in-law", "forget-" then "me-not") or one of four letters or more ("twenty-" then
/// "seven-year-old"). A syllable is shorter and no such word ("moth-" then "er-in-law", "dou-" then "ble-edged"), and
/// the word it ends is joined. A three-letter word ("devil-" then "may-care") is taken for a syllable, and so are
/// "teen" and "teenth", which end numbers ("nine-" then "teenth-century", "seven-" then "teen-year-old").
static int kpp_starts_compound_tail(const KPLChar *chars, size_t count) {
    static const char *const words[] = {"a", "and", "at", "by", "do", "for", "go", "in", "it", "me", "of", "on", "or",
                                        "the", "to", "up"};
    if (!kpp_word_is_hyphenated(chars, count)) {
        return 0;
    }
    size_t length = 0;
    while (length < count && kpp_is_letter_code(chars[length].code)) {
        length++;
    }
    if (length == 4 || length == 6) {
        static const char teenth[] = "teenth";
        size_t at = 0;
        while (at < length && kpp_lower_code(chars[at].code) == (uint32_t)(unsigned char)teenth[at]) {
            at++;
        }
        if (at == length) {
            return 0;
        }
    }
    if (length >= 4) {
        return 1;
    }
    for (size_t word = 0; word < sizeof(words) / sizeof(words[0]); word++) {
        if (strlen(words[word]) != length) {
            continue;
        }
        size_t at = 0;
        while (at < length && kpp_lower_code(chars[at].code) == (uint32_t)(unsigned char)words[word][at]) {
            at++;
        }
        if (at == length) {
            return 1;
        }
    }
    return 0;
}

/// Whether the word ending before before[start] and the one before it are both in capitals, with no lowercase letter
/// and three capitals or more between them: a run of words set in capitals ("THE COLDEST WIN-", "IT WAS A COLD WIN-",
/// "THE KEEPER'S WIN-", "MAMA AND PA-"), whose last word breaks as any other word does, not a shout or an abbreviation
/// among ordinary words ("VERY CA-", "FBI DNA-"). An apostrophe between letters belongs to the word.
static int kpp_after_capital_words(const KPLChar *before, size_t start) {
    size_t at = start;
    size_t total = 0;
    for (int words = 0; words < 2; words++) {
        while (at > 0 && !kpp_is_letter_code(before[at - 1].code)) {
            at--;
        }
        size_t capitals = 0;
        while (at > 0) {
            uint32_t code = before[at - 1].code;
            if ((code == '\'' || code == 0x2019) && at > 1 && kpp_is_letter_code(before[at - 2].code) && capitals > 0) {
                at--;
                continue;
            }
            if (!kpp_is_letter_code(code)) {
                break;
            }
            if (kpp_is_lowercase_code(code)) {
                return 0;
            }
            capitals += kpp_is_uppercase_code(code) ? 1u : 0u;
            at--;
        }
        if (capitals == 0) {
            return 0;
        }
        total += capitals;
    }
    return total >= 3;
}

/// How two wrapped lines of one paragraph join: KPPJoinSpace (a space), KPPJoinTight (nothing between: a dash that
/// touches a letter on either side of the break, "old—" then "swallowing", "from" then "—she"), or KPPJoinDehyphen
/// (drop the line-end hyphen and join: a word broken across lines, "unremark-" then "able", the next line starting
/// with a lowercase letter, or a word in capitals going on in capitals: "UNBELIEV-" then "ABLE", though not a
/// shouted stammer, "NO-" then "NOT"). A compound broken at its own hyphen ("well-" then "known", "LIGHT-" then
/// "HOUSE") is joined the same way. A whole word of two to six capitals before a lowercase rest keeps its hyphen
/// ("DNA-" then "based", "UNESCO-" then "listed") unless it ends a run of words in capitals (kpp_after_capital_words:
/// "THE COLDEST WIN-" then "ter" is broken as any other word), and so does any other hyphen before a capital or a
/// digit, the text's own ("W-" then "What", "Mac-" then "Donald", "COVID-" then "19"), tight.
enum { KPPJoinSpace = 0, KPPJoinTight = 1, KPPJoinDehyphen = 2 };

static int kpp_line_join(const KPLPage *page, const KPLLine *previous, const KPLLine *next) {
    if (previous == NULL || next == NULL || previous->charCount == 0 || next->charCount == 0) {
        return KPPJoinSpace;
    }
    if (kpp_lines_join_unspaced(page, previous, next)) {
        return KPPJoinTight;
    }
    const KPLChar *before = kpp_line_chars(page, previous);
    const KPLChar *after = kpp_line_chars(page, next);
    size_t end = previous->charCount;
    while (end > 0 && kpl_is_whitespace(before[end - 1].code)) {
        end--;
    }
    size_t start = 0;
    while (start < next->charCount && kpl_is_whitespace(after[start].code)) {
        start++;
    }
    if (end < 2 || start >= next->charCount) {
        return KPPJoinSpace;
    }
    uint32_t last = before[end - 1].code, beforeLast = before[end - 2].code;
    uint32_t first = after[start].code;
    uint32_t second = start + 1 < next->charCount ? after[start + 1].code : 0;
    size_t capitals = 0;  // the capitals that end the line before its hyphen, if its last word is all capitals
    for (size_t index = end - 1; index > 0 && kpp_is_letter_code(before[index - 1].code); index--) {
        capitals = kpp_is_uppercase_code(before[index - 1].code) ? capitals + 1 : 0;
        if (capitals == 0) {
            break;
        }
    }
    int capitalsLine = capitals >= 2 && kpp_after_capital_words(before, end - 1 - capitals);
    int shouted = capitals >= 2 && kpp_is_uppercase_code(first) && kpp_is_uppercase_code(second);
    if (end == previous->charCount && last == '-' && kpp_is_letter_code(beforeLast)
        && (kpp_is_lowercase_code(first) || shouted)) {
        if (kpp_is_suspended_hyphen(after + start, next->charCount - start)) {
            return KPPJoinSpace;  // "pre-" then "and post-storm": the hyphen stands for a word's missing half
        }
        if (kpp_is_stutter(before, end, after + start, next->charCount - start, shouted)
            || kpp_starts_compound_tail(after + start, next->charCount - start)) {
            return KPPJoinTight;  // "d-" then "don't": a stammer keeps its hyphen; so does "face-" then "to-face"
        }
        if (capitals >= 2 && capitals <= 6 && !shouted && !capitalsLine && (end - 1 - capitals == 0
                || !kpp_is_letter_code(before[end - 2 - capitals].code))) {
            return KPPJoinTight;  // "DNA-" then "based": a short word in capitals is not broken before a lowercase rest
        }
        return KPPJoinDehyphen;
    }
    if (end == previous->charCount && last == '-' && kpp_is_letter_code(beforeLast)
        && (kpp_is_uppercase_code(first) || (first >= '0' && first <= '9'))) {
        return KPPJoinTight;  // "W-" then "What", "non-" then "English": a lowercase word never breaks before a capital
    }
    if (end == previous->charCount && (last == 0x2014 || last == 0x2013) && kpp_is_letter_code(beforeLast)
        && start == 0) {
        return KPPJoinTight;
    }
    if (start == 0 && first == 0x2014 && second != 0 && !kpl_is_whitespace(second)
        && kpp_is_letter_code(last)) {
        return KPPJoinTight;
    }
    return KPPJoinSpace;
}

/// Drops the paragraph text's last unit (a line-end hyphen), trimming style ranges that reached it.
static void kpp_drop_last_unit(KPPText *text, KPPRanges *italic, KPPRanges *bold) {
    if (text->length == 0) {
        return;
    }
    text->length--;
    KPPRanges *lists[2] = {italic, bold};
    for (size_t list = 0; list < 2; list++) {
        for (size_t index = 0; index < lists[list]->count; index++) {
            KPPRange *range = &lists[list]->items[index];
            if (range->location >= text->length) {
                range->length = 0;
            } else if (range->location + range->length > text->length) {
                range->length = text->length - range->location;
            }
        }
    }
}

/// A tall, thin rectangle (a table's or quote box's vertical side) crossing the rule's middle.
static int kpp_vertical_stroke_crosses(const KPLPage *page, KPLRect rule, size_t selfIndex) {
    float midY = (rule.y0 + rule.y1) / 2;
    for (size_t index = 0; index < page->vectorCount; index++) {
        if (index == selfIndex || !page->vectors[index].isRectangle) {
            continue;
        }
        KPLRect box = page->vectors[index].box;
        if (box.x1 - box.x0 > 4 || box.y1 - box.y0 <= 4) {
            continue;
        }
        float midX = (box.x0 + box.x1) / 2;
        if (midX < rule.x0 || midX > rule.x1) {
            continue;
        }
        if (box.y0 <= midY && midY <= box.y1) {
            return 1;
        }
    }
    return 0;
}

static int kpp_rule_crosses_text(const KPLPage *page, KPLRect box, float centre, float verticalPad) {
    for (size_t index = 0; index < page->lineCount; index++) {
        const KPLLine *line = &page->lines[index];
        if (kpp_line_whitespace_only(page, line)) {
            continue;
        }
        if (centre < line->box.y0 - verticalPad || centre > line->box.y1 + verticalPad) {
            continue;
        }
        if (box.x0 <= line->box.x1 && box.x1 >= line->box.x0) {
            return 1;
        }
    }
    return 0;
}

typedef struct {
    float y;
    float x0;
    float x1;
} KPPRule;

static int kpp_compare_rules(const void *a, const void *b) {
    float x = ((const KPPRule *)a)->y;
    float y = ((const KPPRule *)b)->y;
    return (x > y) - (x < y);
}

/// Vertical centres, top to bottom, of drawn horizontal rules that separate paragraphs: at most 4 pt tall, at least
/// 40% of the page wide (or centered and at least 25%), not in the outer 12 pt, not crossed by a table's vertical
/// stroke, not crossing a text line (an underline or strike-through). Strokes within 6 pt that overlap in x are one
/// rule. Writes the number of centres to `*outCount` and the centres to a newly allocated `*out` (NULL when there are
/// none). Returns 0 when memory runs out.
static int kpp_scene_break_rules(const KPLPage *page, float **out, size_t *outCount) {
    *out = NULL;
    *outCount = 0;
    float pageWidth = page->pageBox.x1 - page->pageBox.x0;
    if (pageWidth < 1 || page->vectorCount == 0) {
        return 1;
    }
    float pageMidX = (page->pageBox.x0 + page->pageBox.x1) * 0.5f;
    KPPRule *rules = kpp_malloc(page->vectorCount * sizeof(KPPRule));
    if (rules == NULL) {
        return 0;
    }
    size_t count = 0;
    for (size_t index = 0; index < page->vectorCount; index++) {
        KPLRect box = page->vectors[index].box;
        if (box.y1 - box.y0 > 4) {
            continue;
        }
        float ruleWidth = box.x1 - box.x0;
        int isWideRule = ruleWidth >= pageWidth * 0.4f;
        float ruleMidX = (box.x0 + box.x1) * 0.5f;
        int isCenteredRule = ruleWidth >= pageWidth * 0.25f && fabsf(ruleMidX - pageMidX) <= pageWidth * 0.08f;
        if (!isWideRule && !isCenteredRule) {
            continue;
        }
        float centre = (box.y0 + box.y1) / 2;
        if (centre - page->pageBox.y0 < 12 || page->pageBox.y1 - centre < 12) {
            continue;
        }
        if (kpp_vertical_stroke_crosses(page, box, index)) {
            continue;
        }
        float verticalPad = isWideRule ? 0.0f : 2.0f;
        if (kpp_rule_crosses_text(page, box, centre, verticalPad)) {
            continue;
        }
        rules[count].y = centre;
        rules[count].x0 = box.x0;
        rules[count].x1 = box.x1;
        count++;
    }
    if (count > 1) {
        qsort(rules, count, sizeof(KPPRule), kpp_compare_rules);
    }
    size_t kept = 0;
    for (size_t index = 0; index < count; index++) {
        KPPRule rule = rules[index];
        int sameStroke = 0;
        for (size_t prior = 0; prior < kept; prior++) {
            if (rule.y - rules[prior].y <= 6 && rules[prior].x0 <= rule.x1 && rule.x0 <= rules[prior].x1) {
                sameStroke = 1;
                break;
            }
        }
        if (!sameStroke) {
            rules[kept++] = rule;
        }
    }
    if (kept == 0) {
        free(rules);
        return 1;
    }
    float *centres = kpp_malloc(kept * sizeof(float));
    if (centres == NULL) {
        free(rules);
        return 0;
    }
    for (size_t index = 0; index < kept; index++) {
        centres[index] = rules[index].y;
    }
    free(rules);
    *out = centres;
    *outCount = kept;
    return 1;
}

static int kpp_in_top_margin(const KPLPage *page, const KPLBlock *block) {
    float pageHeight = page->pageBox.y1 - page->pageBox.y0;
    return pageHeight > 0.0f && block->box.y1 < page->pageBox.y0 + pageHeight * KPPTopMarginBand;
}

static int kpp_in_bottom_margin(const KPLPage *page, const KPLBlock *block) {
    float pageHeight = page->pageBox.y1 - page->pageBox.y0;
    return pageHeight > 0.0f && block->box.y0 > page->pageBox.y1 - pageHeight * KPPBottomMarginBand;
}

static int kpp_has_drawn_in_vertical_band(const KPLPage *page, float y0, float y1) {
    float pageWidth = page->pageBox.x1 - page->pageBox.x0;
    float pageHeight = page->pageBox.y1 - page->pageBox.y0;
    for (size_t index = 0; index < page->vectorCount; index++) {
        KPLRect box = page->vectors[index].box;
        float w = box.x1 - box.x0;
        float h = box.y1 - box.y0;
        // Skip full-page background or clip rectangles (browsers draw one behind each page).
        if (w > pageWidth * 0.9f && h > pageHeight * 0.5f) {
            continue;
        }
        float cy = (box.y0 + box.y1) * 0.5f;
        if (cy > y0 - 2.0f && cy < y1 + 2.0f) {
            return 1;
        }
    }
    return 0;
}

static int kpp_has_text_in_vertical_band(const KPLPage *page, float y0, float y1, size_t ignoreA, size_t ignoreB) {
    for (size_t index = 0; index < page->blockCount; index++) {
        if (index == ignoreA || index == ignoreB) {
            continue;
        }
        const KPLBlock *block = &page->blocks[index];
        if (kpp_block_whitespace_only(page, block)) {
            continue;
        }
        float cy = (block->box.y0 + block->box.y1) * 0.5f;
        if (cy > y0 && cy < y1) {
            return 1;
        }
    }
    return 0;
}

/// Appends a line's characters to `text`, recording italic and bold runs in UTF-16 offsets.
static int kpp_append_line(const KPLPage *page, const KPLLine *line, KPPText *text, KPPRanges *italic, KPPRanges *bold) {
    const KPLChar *chars = kpp_line_chars(page, line);
    int trackStyles = (italic != NULL || bold != NULL);
    int inItalic = 0;
    size_t italicStart = 0;
    int inBold = 0;
    size_t boldStart = 0;
    for (size_t index = 0; index < line->charCount; index++) {
        const KPLChar *ch = &chars[index];
        size_t position = text->length;
        size_t added = 0;
        if (!kpp_text_append_code(text, ch->code, &added)) {
            return 0;
        }
        if (!trackStyles) {
            continue;
        }
        int isItalic = (ch->flags & KPL_CHAR_ITALIC) != 0;
        int isBold = (ch->flags & (KPL_CHAR_BOLD | KPL_CHAR_DRAWN_BOLD)) != 0;
        if (italic != NULL) {
            if (isItalic) {
                if (!inItalic) {
                    inItalic = 1;
                    italicStart = position;
                }
            } else if (inItalic) {
                if (!kpp_append_range(italic, italicStart, position - italicStart)) {
                    return 0;
                }
                inItalic = 0;
            }
        }
        if (bold != NULL) {
            if (isBold) {
                if (!inBold) {
                    inBold = 1;
                    boldStart = position;
                }
            } else if (inBold) {
                if (!kpp_append_range(bold, boldStart, position - boldStart)) {
                    return 0;
                }
                inBold = 0;
            }
        }
    }
    if (trackStyles) {
        size_t lineEnd = text->length;
        if (inItalic && italic != NULL && !kpp_append_range(italic, italicStart, lineEnd - italicStart)) {
            return 0;
        }
        if (inBold && bold != NULL && !kpp_append_range(bold, boldStart, lineEnd - boldStart)) {
            return 0;
        }
    }
    return 1;
}

// MARK: - Builder

typedef struct {
    size_t pageIndex;
    size_t insertIndex;
    float gap;
    float upperLineHeight;
    int isEdgeBlankBlock;
    int betweenProse;   // both blocks are body prose (see kpp_block_is_body_prose)
    float lineGap;      // the empty space between the lines of a paragraph there (negative where they overlap)
    float pageLineGap;  // the page's usual such space (kpp_page_line_gap), NAN when no block has two lines
    float tailGap;      // the space above the upper block's last line, NAN when it has one line
} KPPGapCandidate;

/// How many boundaries in a row have about the same gap as candidates[index] (within 15% and a point), counting it:
/// the candidates are sorted by page and position, so its neighbours in the array are the boundaries next to it when
/// they are candidates too. A run goes on from a page's last boundary to the next page's first (the paragraph between
/// them crosses the page turn), as a spaced passage often runs across a page turn. `entryCounts` holds each page's
/// entry count before any scene break was added (NULL: a run stays on one page). Counting stops at `limit`, both
/// directions together, as the caller only asks whether a run is shorter than that: a long spaced passage across many
/// pages costs each of its boundaries a few steps, not the whole passage.
static size_t kpp_spaced_run_length(const KPPGapCandidate *candidates, size_t count, size_t index,
                                    const size_t *entryCounts, size_t pageCount, size_t limit) {
    const KPPGapCandidate *c = &candidates[index];
    size_t length = 1;
    for (int step = -1; step <= 1 && length < limit; step += 2) {
        size_t at = index;
        size_t page = c->pageIndex;
        size_t position = c->insertIndex;
        while (length < limit && (step < 0 ? at > 0 : at + 1 < count)) {
#ifdef KPP_TESTING
            kpp_test_run_steps++;
#endif
            at = step < 0 ? at - 1 : at + 1;
            const KPPGapCandidate *n = &candidates[at];
            if (n->isEdgeBlankBlock || fabsf(n->gap - c->gap) > 0.15f * c->gap + 1.0f) {
                break;
            }
            int follows;
            if (n->pageIndex == page) {
                size_t apart = n->insertIndex > position ? n->insertIndex - position : position - n->insertIndex;
                follows = apart == 1;
            } else if (entryCounts == NULL || n->pageIndex >= pageCount || page >= pageCount) {
                follows = 0;
            } else if (n->pageIndex == page + 1) {
                follows = position + 1 == entryCounts[page] && n->insertIndex == 1;
            } else if (n->pageIndex + 1 == page) {
                follows = position == 1 && n->insertIndex + 1 == entryCounts[n->pageIndex];
            } else {
                follows = 0;
            }
            if (!follows) {
                break;
            }
            page = n->pageIndex;
            position = n->insertIndex;
            length++;
        }
    }
    return length;
}

typedef struct {
    size_t pageIndex;
    size_t entryIndex;
    float lineHeight;
} KPPSingleLine;

struct KPPBuilder {
    KPPPage *pages;
    size_t pageCount;
    size_t pageCapacity;
    KPPFloats allGaps;
    size_t tightBoundaryCount;  // paragraphs that follow the one above with no space between (first-line indent only)
    KPPFloats allLineHeights;
    KPPGapCandidate *candidates;
    size_t candidateCount;
    size_t candidateCapacity;
    KPPSingleLine *singles;
    size_t singleCount;
    size_t singleCapacity;
    KPPFloats scratch;
    int failed;  // memory ran out: every later call fails, and kpp_builder_finish gives NULL
};

KPPBuilder *kpp_builder_new(void) {
    return kpp_calloc(1, sizeof(KPPBuilder));
}

/// Frees the builder and whatever it still holds, the pages it has made included (until kpp_builder_finish moves
/// them into the document).
static void kpp_builder_free(KPPBuilder *builder) {
    if (builder == NULL) {
        return;
    }
    kpp_pages_free(builder->pages, builder->pageCount);
    free(builder->allGaps.items);
    free(builder->allLineHeights.items);
    free(builder->candidates);
    free(builder->singles);
    free(builder->scratch.items);
    free(builder);
}

static int kpp_add_candidate(KPPBuilder *builder, KPPGapCandidate candidate) {
    if (!kpp_reserve((void **)&builder->candidates, &builder->candidateCapacity, builder->candidateCount + 1,
                     sizeof(KPPGapCandidate))) {
        return 0;
    }
    builder->candidates[builder->candidateCount++] = candidate;
    return 1;
}

static int kpp_add_single(KPPBuilder *builder, size_t pageIndex, size_t entryIndex, const KPLLine *line) {
    float lineHeight = line->box.y1 - line->box.y0;
    if (lineHeight <= 2.0f) {
        return 1;
    }
    if (!kpp_reserve((void **)&builder->singles, &builder->singleCapacity, builder->singleCount + 1,
                     sizeof(KPPSingleLine))) {
        return 0;
    }
    KPPSingleLine info = { pageIndex, entryIndex, lineHeight };
    builder->singles[builder->singleCount++] = info;
    return 1;
}

static const size_t KPPNone = (size_t)-1;

/// Runs the per-page rules over one page and appends its entries. Returns 0 on memory failure.
static int kpp_process_page(KPPBuilder *builder, const KPLPage *page, KPPPage *entries) {
    size_t pageIndex = builder->pageCount;
    float *rules = NULL;
    size_t ruleCount = 0;
    if (!kpp_scene_break_rules(page, &rules, &ruleCount)) {
        return 0;
    }
    float pageMeasure = 0.0f;
    if (!kpp_page_line_measure(page, &builder->scratch, &pageMeasure)) {
        free(rules);
        return 0;
    }
    float columnLeft = 0.0f, columnRight = 0.0f;
    kpp_page_column(page, pageMeasure, &columnLeft, &columnRight);
    float indent = kpp_page_first_line_indent(page, pageMeasure, columnLeft);
    float pageWidth = page->pageBox.x1 - page->pageBox.x0;
    float pageMidX = (page->pageBox.x0 + page->pageBox.x1) * 0.5f;
    int ok = 1;

    size_t firstTextBlock = KPPNone;
    size_t lastTextBlock = KPPNone;
    size_t firstBodyBlock = KPPNone;
    size_t lastBodyBlock = KPPNone;
    for (size_t blockIndex = 0; blockIndex < page->blockCount && ok; blockIndex++) {
        const KPLBlock *block = &page->blocks[blockIndex];
        if (kpp_block_skippable(page, block)) {
            continue;
        }
        if (firstTextBlock == KPPNone) {
            firstTextBlock = blockIndex;
        }
        lastTextBlock = blockIndex;
        if (!kpp_in_top_margin(page, block) && !kpp_in_bottom_margin(page, block)) {
            if (firstBodyBlock == KPPNone) {
                firstBodyBlock = blockIndex;
            }
            lastBodyBlock = blockIndex;
        }
        for (size_t index = 0; index < block->lineCount && ok; index++) {
            const KPLLine *line = &page->lines[block->firstLine + index];
            if (kpp_line_whitespace_only(page, line) || kpp_is_margin_page_number_line(page, line)) {
                continue;
            }
            float lineHeight = line->box.y1 - line->box.y0;
            if (lineHeight > 2.0f) {
                ok = kpp_floats_push(&builder->allLineHeights, lineHeight);
            }
        }
    }

    size_t nextRule = 0;
    size_t previousTextBlock = KPPNone;
    size_t firstBodyEntryIndex = KPPNone;
    size_t lastBodyEndEntryIndex = KPPNone;
    KPPText text = { NULL, 0, 0 };
    KPPRanges italicRaw = { NULL, 0, 0 };
    KPPRanges boldRaw = { NULL, 0, 0 };

    float pageLineGap = kpp_page_line_gap(page);
    for (size_t blockIndex = 0; blockIndex < page->blockCount && ok; blockIndex++) {
        const KPLBlock *block = &page->blocks[blockIndex];
        if (kpp_block_skippable(page, block)) {
            continue;
        }
        // Rules above this block come first, in page order, unless this is a bottom-margin footer drawn before the
        // body (it must not pull mid-page rules ahead of the page's opening text).
        int skipRulesBeforeEarlyFooter = (previousTextBlock == KPPNone && firstBodyBlock != KPPNone
                                          && kpp_in_bottom_margin(page, block));
        int emittedRuleBeforeBlock = 0;
        if (!skipRulesBeforeEarlyFooter) {
            while (ok && nextRule < ruleCount && rules[nextRule] < block->box.y0) {
                ok = kpp_emit_scene_break(entries);
                nextRule++;
                emittedRuleBeforeBlock = 1;
            }
        }
        if (ok && previousTextBlock != KPPNone && !emittedRuleBeforeBlock) {
            const KPLBlock *previous = &page->blocks[previousTextBlock];
            float gap = block->box.y0 - previous->box.y1;
            // No space between paragraphs: the gap is no wider than the one between the lines of a paragraph
            // (which line spacing of 1.15 or more opens up) and a point.
            float lineGap = kpp_block_line_gap(page, previous);
            if (isnan(lineGap)) {
                lineGap = kpp_block_line_gap(page, block);
            }
            if (isnan(lineGap)) {
                lineGap = pageLineGap;  // two one-line paragraphs (dialogue): the page's paragraphs say
            }
            if (isnan(lineGap)) {
                lineGap = 0.0f;  // no paragraph of two lines on the page: boxes that touch
            }
            if (gap <= fmaxf(2.0f, lineGap + 1.0f)) {
                builder->tightBoundaryCount++;
            } else {
                int isTopHeader = (previousTextBlock == firstTextBlock && kpp_in_top_margin(page, previous));
                int isBottomFooter = (blockIndex == lastTextBlock && kpp_in_bottom_margin(page, block));
                if (!isTopHeader && !isBottomFooter
                    && !kpp_has_drawn_in_vertical_band(page, previous->box.y1, block->box.y0)
                    && !kpp_has_text_in_vertical_band(page, previous->box.y1, block->box.y0, previousTextBlock,
                                                      blockIndex)) {
                    ok = kpp_floats_push(&builder->allGaps, gap);
                    float upperLineHeight = 0.0f;
                    float tailGap = NAN;
                    const KPLLine *lastLine = NULL;
                    for (size_t back = previous->lineCount; back > 0; back--) {
                        const KPLLine *line = &page->lines[previous->firstLine + back - 1];
                        if (kpp_line_whitespace_only(page, line)) {
                            continue;
                        }
                        if (lastLine == NULL) {
                            lastLine = line;
                            upperLineHeight = line->box.y1 - line->box.y0;
                        } else {
                            tailGap = lastLine->box.y0 - line->box.y1;
                            break;
                        }
                    }
                    int betweenProse
                        = kpp_block_is_body_prose(page, previous, pageMeasure, columnLeft, columnRight, indent)
                          && kpp_block_is_body_prose(page, block, pageMeasure, columnLeft, columnRight, indent);
                    KPPGapCandidate candidate = { pageIndex, entries->count, gap, upperLineHeight, 0, betweenProse,
                                                  lineGap, pageLineGap, tailGap };
                    ok = ok && kpp_add_candidate(builder, candidate);
                }
            }
        }

        if (blockIndex == firstBodyBlock && firstBodyEntryIndex == KPPNone) {
            firstBodyEntryIndex = entries->count;
        }

        // One block is one paragraph: wrapped prose lines join with a space, deliberate short lines keep `\n`. A
        // drawn rule between two lines of one block still splits it.
        const KPLLine *previousLine = NULL;
        const KPLLine *segmentFirstLine = NULL;
        size_t segmentLineCount = 0;
        int keptLine = 0;
        for (size_t index = 0; index < block->lineCount && ok; index++) {
            const KPLLine *line = &page->lines[block->firstLine + index];
            if (kpp_line_whitespace_only(page, line) || kpp_is_margin_page_number_line(page, line)) {
                continue;
            }
            keptLine = 1;
            if (!skipRulesBeforeEarlyFooter && nextRule < ruleCount && rules[nextRule] < line->box.y0) {
                if (text.length > 0) {
                    int centered = segmentLineCount == 1 && segmentFirstLine != NULL
                        && kpp_is_line_centered(page, segmentFirstLine, pageMeasure, columnLeft, columnRight);
                    size_t entryIndex = entries->count;
                    ok = kpp_emit_block(entries, &text, &italicRaw, &boldRaw, centered, 0);
                    if (ok && segmentLineCount == 1 && segmentFirstLine != NULL) {
                        ok = kpp_add_single(builder, pageIndex, entryIndex, segmentFirstLine);
                    }
                    italicRaw.count = 0;
                    boldRaw.count = 0;
                    previousLine = NULL;
                    segmentFirstLine = NULL;
                    segmentLineCount = 0;
                }
                while (ok && nextRule < ruleCount && rules[nextRule] < line->box.y0) {
                    ok = kpp_emit_scene_break(entries);
                    nextRule++;
                }
            }
            if (ok && text.length > 0 && previousLine != NULL
                && kpp_dialogue_lines(page, previousLine, line, columnLeft, indent)) {
                int centered = segmentLineCount == 1 && segmentFirstLine != NULL
                    && kpp_is_line_centered(page, segmentFirstLine, pageMeasure, columnLeft, columnRight);
                size_t entryIndex = entries->count;
                ok = kpp_emit_block(entries, &text, &italicRaw, &boldRaw, centered, 0);
                if (ok && segmentLineCount == 1 && segmentFirstLine != NULL) {
                    ok = kpp_add_single(builder, pageIndex, entryIndex, segmentFirstLine);
                }
                italicRaw.count = 0;
                boldRaw.count = 0;
                previousLine = NULL;
                segmentFirstLine = NULL;
                segmentLineCount = 0;
            }
            if (ok && text.length > 0) {
                int keepBreak = kpp_should_keep_line_break(page, previousLine, line, pageMeasure);
                if (keepBreak) {
                    ok = kpp_text_append_unit(&text, '\n');
                } else {
                    int join = kpp_line_join(page, previousLine, line);
                    if (join == KPPJoinDehyphen) {
                        kpp_drop_last_unit(&text, &italicRaw, &boldRaw);
                    } else if (join == KPPJoinSpace) {
                        ok = kpp_text_append_unit(&text, ' ');
                    }
                }
            }
            if (segmentLineCount == 0) {
                segmentFirstLine = line;
            }
            segmentLineCount++;
            ok = ok && kpp_append_line(page, line, &text, &italicRaw, &boldRaw);
            previousLine = line;
        }
        if (ok && text.length > 0) {
            int centered = segmentLineCount == 1 && segmentFirstLine != NULL
                && kpp_is_line_centered(page, segmentFirstLine, pageMeasure, columnLeft, columnRight);
            size_t entryIndex = entries->count;
            ok = kpp_emit_block(entries, &text, &italicRaw, &boldRaw, centered, 0);
            if (ok && segmentLineCount == 1 && segmentFirstLine != NULL) {
                ok = kpp_add_single(builder, pageIndex, entryIndex, segmentFirstLine);
            }
            italicRaw.count = 0;
            boldRaw.count = 0;
        }
        if (blockIndex == lastBodyBlock) {
            lastBodyEndEntryIndex = entries->count;
        }
        // A block whose only lines were margin page numbers yields nothing, so the gap to it is no scene break.
        if (keptLine) {
            previousTextBlock = blockIndex;
        }
    }
    while (ok && nextRule < ruleCount) {
        ok = kpp_emit_scene_break(entries);
        nextRule++;
    }
    free(text.units);
    free(italicRaw.items);
    free(boldRaw.items);
    free(rules);

    // A blank-paragraph scene break that landed at the very top or bottom of a page leaves a centered
    // whitespace-only block with no neighbour on its outer side; record it so the page break cannot swallow it.
    if (ok && firstBodyBlock != KPPNone && lastBodyBlock != KPPNone && pageWidth > 1.0f) {
        const KPLBlock *firstBody = &page->blocks[firstBodyBlock];
        const KPLBlock *lastBody = &page->blocks[lastBodyBlock];
        for (size_t wsIndex = 0; wsIndex < page->blockCount && ok; wsIndex++) {
            const KPLBlock *ws = &page->blocks[wsIndex];
            if (!kpp_block_whitespace_only(page, ws) || !kpp_block_has_any_char(page, ws)) {
                continue;
            }
            float wy0 = ws->box.y0;
            float wy1 = ws->box.y1;
            float wcy = (wy0 + wy1) * 0.5f;
            float wmid = (ws->box.x0 + ws->box.x1) * 0.5f;
            if (wcy - page->pageBox.y0 < 12.0f || page->pageBox.y1 - wcy < 12.0f) {
                continue;
            }
            if (fabsf(wmid - pageMidX) > pageWidth * 0.10f) {
                continue;
            }
            int overlapsText = 0;
            for (size_t textIndex = 0; textIndex < page->blockCount; textIndex++) {
                const KPLBlock *other = &page->blocks[textIndex];
                if (kpp_block_whitespace_only(page, other)) {
                    continue;
                }
                if (wy0 < other->box.y1 && wy1 > other->box.y0) {
                    overlapsText = 1;
                    break;
                }
            }
            if (overlapsText) {
                continue;
            }
            if (wy0 > lastBody->box.y1 && lastBodyEndEntryIndex != KPPNone) {
                float gap = wy0 - lastBody->box.y1;
                if (gap > 2.0f && !kpp_has_drawn_in_vertical_band(page, lastBody->box.y1, wy1)) {
                    KPPGapCandidate candidate = { pageIndex, lastBodyEndEntryIndex, gap, 0.0f, 1, 0, 0.0f, NAN, NAN };
                    ok = kpp_add_candidate(builder, candidate);
                }
            } else if (wy1 < firstBody->box.y0 && firstBodyEntryIndex != KPPNone) {
                float gap = firstBody->box.y0 - wy1;
                if (gap > 2.0f && !kpp_has_drawn_in_vertical_band(page, wy0, firstBody->box.y0)) {
                    KPPGapCandidate candidate = { pageIndex, firstBodyEntryIndex, gap, 0.0f, 1, 0, 0.0f, NAN, NAN };
                    ok = kpp_add_candidate(builder, candidate);
                }
            }
        }
    }
    return ok;
}

/// Runs the per-page rules over blocks [firstBlock, firstBlock + blockCount) of `page` alone, as if they were the
/// whole page, in the frame whose page box is `box`. A page that holds a sideways group read in its own frame
/// (KPLPage.sideBlockCount) is processed one frame at a time, so that the margin, centring, page-number, gap and
/// drawn-rule tests of each frame only ever compare boxes of that frame. Drawn vectors are in the main frame only.
static int kpp_process_frame(KPPBuilder *builder, const KPLPage *page, KPPPage *entries, size_t firstBlock,
                             size_t blockCount, KPLRect box, int withVectors) {
    if (blockCount == 0) {
        return 1;
    }
    size_t firstLine = page->blocks[firstBlock].firstLine;
    const KPLBlock *lastBlock = &page->blocks[firstBlock + blockCount - 1];
    size_t lineEnd = lastBlock->firstLine + lastBlock->lineCount;
    if (lineEnd < firstLine || lineEnd > page->lineCount) {
        return 1;  // not the contiguous lines KudosPDFLayout promises: nothing sensible to do
    }
    KPLBlock *blocks = kpp_malloc(blockCount * sizeof(KPLBlock));
    if (blocks == NULL) {
        return 0;
    }
    for (size_t index = 0; index < blockCount; index++) {
        blocks[index] = page->blocks[firstBlock + index];
        blocks[index].firstLine -= firstLine;
    }
    KPLPage view = *page;
    view.pageBox = box;
    view.lines = page->lines + firstLine;
    view.lineCount = lineEnd - firstLine;
    view.blocks = blocks;
    view.blockCount = blockCount;
    view.sideFirstBlock = 0;
    view.sideBlockCount = 0;
    if (!withVectors) {
        view.vectors = NULL;
        view.vectorCount = 0;
    }
    int ok = kpp_process_page(builder, &view, entries);
    free(blocks);
    return ok;
}

KPLError kpp_builder_add_page(KPPBuilder *builder, const KPLPage *page) {
    if (builder == NULL || page == NULL) {
        return KPL_ERR_ARGUMENT;
    }
    if (builder->failed) {
        return KPL_ERR_MEMORY;
    }
    if (page->error == KPL_ERR_MEMORY) {
        // Memory ran out while the page was laid out: an empty page would stand in for one that has text.
        builder->failed = 1;
        return KPL_ERR_MEMORY;
    }
    if (!kpp_reserve((void **)&builder->pages, &builder->pageCapacity, builder->pageCount + 1, sizeof(KPPPage))) {
        builder->failed = 1;
        return KPL_ERR_MEMORY;
    }
    KPPPage *entries = &builder->pages[builder->pageCount];
    memset(entries, 0, sizeof(*entries));
    entries->error = page->error;
    int ok;
    size_t sideCount = page->sideBlockCount;
    int sideAtStart = page->sideFirstBlock == 0;
    int hasSide = sideCount > 0 && sideCount <= page->blockCount
        && (sideAtStart || page->sideFirstBlock + sideCount == page->blockCount);
    if (!hasSide) {
        ok = kpp_process_page(builder, page, entries);
    } else {
        size_t mainFirst = sideAtStart ? sideCount : 0;
        size_t mainCount = page->blockCount - sideCount;
        if (sideAtStart) {
            ok = kpp_process_frame(builder, page, entries, 0, sideCount, page->sideBox, 0)
                && kpp_process_frame(builder, page, entries, mainFirst, mainCount, page->pageBox, 1);
        } else {
            ok = kpp_process_frame(builder, page, entries, mainFirst, mainCount, page->pageBox, 1)
                && kpp_process_frame(builder, page, entries, page->sideFirstBlock, sideCount, page->sideBox, 0);
        }
    }
    if (!ok) {
        // Half a page would read as a whole one, and every later page would follow it: the document fails instead.
        kpp_page_free_contents(entries);
        builder->failed = 1;
        return KPL_ERR_MEMORY;
    }
    builder->pageCount++;
    return KPL_OK;
}

/// A heading, for the space around it: a block set larger than the body, a centred line, or one short line set
/// all in bold (a chapter title in the body's size).
static int kpp_block_is_heading(const KPPBlock *block) {
    if (block->isLargerThanBody || block->isCentered) {
        return 1;
    }
    if (block->boldCount != 1 || block->bold[0].location != 0 || block->bold[0].length != block->length
        || block->length == 0 || block->length > 80) {
        return 0;
    }
    for (size_t index = 0; index < block->length; index++) {
        if (block->text[index] == '\n') {
            return 0;
        }
    }
    return 1;
}

static int kpp_compare_candidates_descending(const void *a, const void *b) {
    const KPPGapCandidate *x = (const KPPGapCandidate *)a;
    const KPPGapCandidate *y = (const KPPGapCandidate *)b;
    if (x->pageIndex != y->pageIndex) {
        return x->pageIndex > y->pageIndex ? -1 : 1;
    }
    if (x->insertIndex != y->insertIndex) {
        return x->insertIndex > y->insertIndex ? -1 : 1;
    }
    return 0;
}

KPPDocument *kpp_builder_finish(KPPBuilder *builder) {
    if (builder == NULL) {
        return NULL;
    }
    KPPDocument *document = builder->failed ? NULL : kpp_calloc(1, sizeof(KPPDocument));
    if (document == NULL) {
        kpp_builder_free(builder);
        return NULL;
    }
    document->pages = builder->pages;
    document->pageCount = builder->pageCount;
    builder->pages = NULL;
    builder->pageCount = 0;
    int ok = 1;

    size_t lineHeightCount = builder->allLineHeights.count;
    float documentMedianLineHeight = 0.0f;
    if (lineHeightCount > 0) {
        float *heights = builder->allLineHeights.items;
        qsort(heights, lineHeightCount, sizeof(float), kpp_compare_float);
        documentMedianLineHeight = heights[lineHeightCount / 2];
        // Single-line display headings clearly taller than body text, tagged before gap breaks shift indices.
        for (size_t index = 0; index < builder->singleCount; index++) {
            KPPSingleLine info = builder->singles[index];
            if (info.lineHeight >= documentMedianLineHeight * 1.12f && info.pageIndex < document->pageCount
                && info.entryIndex < document->pages[info.pageIndex].count) {
                document->pages[info.pageIndex].blocks[info.entryIndex].isLargerThanBody = 1;
            }
        }
    }

    // Scene breaks for empty vertical gaps clearly larger than the document's normal paragraph gap (and at least
    // two line heights tall), plus centered blank-paragraph blocks at page edges.
    // A document whose paragraphs mostly follow one another with no space between (marked by first-line indents
    // alone) has no usual paragraph gap: every gap it has is a candidate, and one blank line (about a line height)
    // is enough, as a manuscript marks its scene breaks.
    size_t gapCount = builder->allGaps.count;
    size_t candidateCount = builder->candidateCount;
    int indentOnly = builder->tightBoundaryCount >= 3 && builder->tightBoundaryCount > gapCount;
    if ((gapCount >= 3 || (indentOnly && gapCount > 0)) && lineHeightCount > 0 && candidateCount > 0) {
        float *gaps = builder->allGaps.items;
        qsort(gaps, gapCount, sizeof(float), kpp_compare_float);
        float documentMedianGap = gaps[gapCount / 2];
        float paragraphGap = indentOnly ? 0.0f : documentMedianGap;
        KPPGapCandidate *candidates = builder->candidates;
        if (candidateCount > 1) {
            qsort(candidates, candidateCount, sizeof(KPPGapCandidate), kpp_compare_candidates_descending);
        }
        size_t *entryCounts = document->pageCount > 0 ? kpp_malloc(document->pageCount * sizeof(size_t)) : NULL;
        if (document->pageCount > 0 && entryCounts == NULL) {
            ok = 0;
        }
        for (size_t pageIndex = 0; entryCounts != NULL && pageIndex < document->pageCount; pageIndex++) {
            entryCounts[pageIndex] = document->pages[pageIndex].count;
        }
        for (size_t index = 0; index < candidateCount && ok; index++) {
            KPPGapCandidate c = candidates[index];
            if (c.pageIndex >= document->pageCount) {
                continue;
            }
            int isBreak = 0;
            if (c.isEdgeBlankBlock) {
                isBreak = c.gap >= documentMedianGap * 0.85f;
            } else if (c.upperLineHeight <= documentMedianLineHeight * 1.5f) {
                float referenceHeight = documentMedianLineHeight > c.upperLineHeight ? documentMedianLineHeight
                                                                                     : c.upperLineHeight;
                // Between two paragraphs of body prose in a book with no space between paragraphs, one blank line
                // is enough: the gap is wider than the space between lines by three quarters of a line's height or
                // more (a blank line set smaller or at tighter spacing than the text, and a face whose lines' boxes
                // overlap, as FreeSerif's tall ones do, still give that). Next to verse, a block quote or a lone line
                // it is that block's own space.
                // A band of under a full line step (line height and gap) does not count inside a run of three or
                // more boundaries in a row with the same space: that is a passage set with space between its
                // paragraphs (a letter, an author's note) inside the book. Two in a row are the breaks around a
                // scene of one paragraph.
                if (indentOnly && c.betweenProse) {
                    // Measured against the page's usual line gap where that is wider and the block above ends at
                    // body size: a block of one or two lines whose own gap a large word or a tighter quote narrows
                    // does not make its boundary a band. A block whose last line is set smaller is measured against
                    // the space above that line where that is narrower, as smaller type is set closer.
                    float lineGap = c.lineGap;
                    if (c.upperLineHeight >= 0.9f * referenceHeight) {
                        lineGap = isnan(c.pageLineGap) ? lineGap : fmaxf(lineGap, c.pageLineGap);
                    } else if (!isnan(c.tailGap)) {
                        lineGap = fminf(lineGap, c.tailGap);
                    }
                    float band = c.gap - lineGap;
                    isBreak = band >= 0.75f * referenceHeight
                              && (kpp_spaced_run_length(candidates, candidateCount, index, entryCounts,
                                                       document->pageCount, 3) < 3
                                  || band >= 0.9f * (referenceHeight + fmaxf(lineGap, 0.0f)));
                } else {
                    isBreak = c.gap >= paragraphGap * 2.2f && c.gap >= referenceHeight * 2.0f;
                }
            }
            if (!isBreak) {
                continue;
            }
            KPPPage *page = &document->pages[c.pageIndex];
            if (c.insertIndex > page->count) {
                continue;
            }
            if (c.insertIndex > 0 && kpp_block_is_scene_break(&page->blocks[c.insertIndex - 1])) {
                continue;
            }
            if (c.insertIndex < page->count && kpp_block_is_scene_break(&page->blocks[c.insertIndex])) {
                continue;
            }
            // Space above or below a heading (see kpp_block_is_heading) is the heading's own, not a scene break.
            int headingBelow = c.insertIndex < page->count && kpp_block_is_heading(&page->blocks[c.insertIndex]);
            int headingAbove = c.insertIndex > 0 && kpp_block_is_heading(&page->blocks[c.insertIndex - 1]);
            if (!c.isEdgeBlankBlock && (headingBelow || headingAbove)) {
                continue;
            }
            KPPBlock marker;
            if (!kpp_make_scene_break(&marker)) {
                ok = 0;
                break;
            }
            if (!kpp_page_insert(page, c.insertIndex, &marker)) {
                kpp_block_free_contents(&marker);
                ok = 0;
                break;
            }
        }
        free(entryCounts);
    }
    kpp_builder_free(builder);
    if (!ok) {
        kpp_document_free(document);
        return NULL;
    }
    return document;
}

// MARK: - Entry points

KPPDocument *kpp_styled_paragraphs(const char *path, KPLError *error) {
    KPLDocument *pdf = kpl_document_open(path, error);
    if (pdf == NULL) {
        return NULL;
    }
    KPPBuilder *builder = kpp_builder_new();
    KPLError added = builder != NULL ? KPL_OK : KPL_ERR_MEMORY;
    size_t pageCount = kpl_document_page_count(pdf);
    for (size_t pageIndex = 0; pageIndex < pageCount && added == KPL_OK; pageIndex++) {
        KPLPage *page = kpl_document_load_page(pdf, pageIndex);
        if (page == NULL) {
            // Memory ran out while the page was read or laid out: the document fails, as for a failed add.
            builder->failed = 1;
            added = KPL_ERR_MEMORY;
            break;
        }
        added = kpp_builder_add_page(builder, page);
        kpl_page_free(page);
    }
    kpl_document_close(pdf);
    // After a failed add the builder has failed too: finishing frees it and gives NULL, never a short document.
    KPPDocument *document = kpp_builder_finish(builder);
    if (document == NULL && error != NULL) {
        *error = KPL_ERR_MEMORY;
    }
    return document;
}

KPLError kpp_page_lines(const KPLPage *page, KPPPage *out) {
    memset(out, 0, sizeof(*out));
    if (page->error == KPL_ERR_MEMORY) {
        return KPL_ERR_MEMORY;  // as kpp_builder_add_page: no empty page standing in for one that has text
    }
    out->error = page->error;
    for (size_t blockIndex = 0; blockIndex < page->blockCount; blockIndex++) {
        const KPLBlock *block = &page->blocks[blockIndex];
        for (size_t index = 0; index < block->lineCount; index++) {
            const KPLLine *line = &page->lines[block->firstLine + index];
            KPPText text = { NULL, 0, 0 };
            if (!kpp_append_line(page, line, &text, NULL, NULL)) {
                free(text.units);
                kpp_page_free_contents(out);
                return KPL_ERR_MEMORY;
            }
            if (text.length == 0) {
                free(text.units);
                continue;
            }
            KPPBlock entry;
            memset(&entry, 0, sizeof(entry));
            entry.text = text.units;
            entry.length = text.length;
            if (!kpp_page_push(out, &entry)) {
                free(text.units);
                kpp_page_free_contents(out);
                return KPL_ERR_MEMORY;
            }
        }
    }
    return KPL_OK;
}

/// kpp_lines over the document's first `maxPages` pages at most.
static KPPDocument *kpp_lines_of_pages(const char *path, size_t maxPages, KPLError *error) {
    KPLDocument *pdf = kpl_document_open(path, error);
    if (pdf == NULL) {
        return NULL;
    }
    KPPDocument *document = kpp_calloc(1, sizeof(KPPDocument));
    size_t pageCount = kpl_document_page_count(pdf);
    if (pageCount > maxPages) {
        pageCount = maxPages;
    }
    if (document == NULL || (pageCount > 0 && (document->pages = kpp_calloc(pageCount, sizeof(KPPPage))) == NULL)) {
        free(document);
        kpl_document_close(pdf);
        if (error != NULL) {
            *error = KPL_ERR_MEMORY;
        }
        return NULL;
    }
    document->pageCount = pageCount;
    int ok = 1;
    for (size_t pageIndex = 0; pageIndex < pageCount && ok; pageIndex++) {
        KPLPage *page = kpl_document_load_page(pdf, pageIndex);
        if (page == NULL) {
            ok = 0;  // memory ran out while the page was read or laid out: the document fails
            break;
        }
        ok = kpp_page_lines(page, &document->pages[pageIndex]) == KPL_OK;
        kpl_page_free(page);
    }
    kpl_document_close(pdf);
    if (!ok) {
        kpp_document_free(document);
        if (error != NULL) {
            *error = KPL_ERR_MEMORY;
        }
        return NULL;
    }
    return document;
}

KPPDocument *kpp_lines(const char *path, KPLError *error) {
    return kpp_lines_of_pages(path, SIZE_MAX, error);
}

KPPDocument *kpp_first_page_lines(const char *path, KPLError *error) {
    return kpp_lines_of_pages(path, 1, error);
}
