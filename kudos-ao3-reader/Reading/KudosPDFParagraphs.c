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

// MARK: - Growable buffers

static int kpp_reserve(void **buffer, size_t *capacity, size_t needed, size_t elementSize) {
    if (needed <= *capacity) {
        return 1;
    }
    size_t newCapacity = *capacity == 0 ? 16 : *capacity;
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

void kpp_document_free(KPPDocument *document) {
    if (document == NULL) {
        return;
    }
    for (size_t pageIndex = 0; pageIndex < document->pageCount; pageIndex++) {
        KPPPage *page = &document->pages[pageIndex];
        for (size_t index = 0; index < page->count; index++) {
            kpp_block_free_contents(&page->blocks[index]);
        }
        free(page->blocks);
    }
    free(document->pages);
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
    KPPRange *merged = malloc(raw->count * sizeof(KPPRange));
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
    int previousIsLetter = (previousNonSpace >= 'a' && previousNonSpace <= 'z')
        || (previousNonSpace >= 'A' && previousNonSpace <= 'Z');
    return lastNonSpace == '-' && previousIsLetter;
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

/// Typical prose line width (p90), or 65% of the page width on pages where every line is short.
static float kpp_page_line_measure(const KPLPage *page, KPPFloats *scratch) {
    float pageWidth = page->pageBox.x1 - page->pageBox.x0;
    if (pageWidth < 1.0f) {
        return 0.0f;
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
                return pageWidth * 0.65f;
            }
        }
    }
    if (scratch->count == 0) {
        return pageWidth * 0.65f;
    }
    qsort(scratch->items, scratch->count, sizeof(float), kpp_compare_float);
    float p90 = scratch->items[(size_t)(0.9f * (float)(scratch->count - 1))];
    if (p90 >= pageWidth * 0.45f) {
        return p90;
    }
    return p90 > pageWidth * 0.65f ? p90 : pageWidth * 0.65f;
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

static int kpp_is_letter_code(uint32_t code) {
    return (code >= 'a' && code <= 'z') || (code >= 'A' && code <= 'Z')
        || (code >= 0x00C0 && code <= 0x024F && code != 0x00D7 && code != 0x00F7);
}

static int kpp_is_lowercase_code(uint32_t code) {
    return (code >= 'a' && code <= 'z') || (code >= 0x00DF && code <= 0x00FF && code != 0x00F7);
}

static int kpp_is_uppercase_code(uint32_t code) {
    return (code >= 'A' && code <= 'Z') || (code >= 0x00C0 && code <= 0x00DE && code != 0x00D7);
}

static uint32_t kpp_lower_ascii(uint32_t code) {
    return code >= 'A' && code <= 'Z' ? code + ('a' - 'A') : code;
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
        uint32_t code = kpp_lower_ascii(before[from + index].code);
        if (length > 1 && !shouted && (code > 'z' || strchr("aeiouy", (int)code) != NULL)) {
            return 0;
        }
        if (code != kpp_lower_ascii(after[index].code)) {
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
        while (at < length && kpp_lower_ascii(chars[at].code) == (uint32_t)(unsigned char)teenth[at]) {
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
        while (at < length && kpp_lower_ascii(chars[at].code) == (uint32_t)(unsigned char)words[word][at]) {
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
/// rule. Returns the number of centres written to a newly allocated `*out`.
static size_t kpp_scene_break_rules(const KPLPage *page, float **out) {
    *out = NULL;
    float pageWidth = page->pageBox.x1 - page->pageBox.x0;
    if (pageWidth < 1 || page->vectorCount == 0) {
        return 0;
    }
    float pageMidX = (page->pageBox.x0 + page->pageBox.x1) * 0.5f;
    KPPRule *rules = malloc(page->vectorCount * sizeof(KPPRule));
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
        return 0;
    }
    float *centres = malloc(kept * sizeof(float));
    if (centres == NULL) {
        free(rules);
        return 0;
    }
    for (size_t index = 0; index < kept; index++) {
        centres[index] = rules[index].y;
    }
    free(rules);
    *out = centres;
    return kept;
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
/// entry count before any scene break was added (NULL: a run stays on one page).
static size_t kpp_spaced_run_length(const KPPGapCandidate *candidates, size_t count, size_t index,
                                    const size_t *entryCounts, size_t pageCount) {
    const KPPGapCandidate *c = &candidates[index];
    size_t length = 1;
    for (int step = -1; step <= 1; step += 2) {
        size_t at = index;
        size_t page = c->pageIndex;
        size_t position = c->insertIndex;
        while ((step < 0 ? at > 0 : at + 1 < count)) {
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
};

KPPBuilder *kpp_builder_new(void) {
    return calloc(1, sizeof(KPPBuilder));
}

static void kpp_builder_free(KPPBuilder *builder) {
    if (builder == NULL) {
        return;
    }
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
    size_t ruleCount = kpp_scene_break_rules(page, &rules);
    float pageMeasure = kpp_page_line_measure(page, &builder->scratch);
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
        for (size_t index = 0; index < block->lineCount; index++) {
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
    KPLBlock *blocks = malloc(blockCount * sizeof(KPLBlock));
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
    if (!kpp_reserve((void **)&builder->pages, &builder->pageCapacity, builder->pageCount + 1, sizeof(KPPPage))) {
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
    builder->pageCount++;   // keep whatever the page yielded, as an unreadable page keeps going
    return ok ? KPL_OK : KPL_ERR_MEMORY;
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
    KPPDocument *document = calloc(1, sizeof(KPPDocument));
    if (document == NULL) {
        kpp_builder_free(builder);
        return NULL;
    }
    document->pages = builder->pages;
    document->pageCount = builder->pageCount;
    builder->pages = NULL;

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
        size_t *entryCounts = document->pageCount > 0 ? malloc(document->pageCount * sizeof(size_t)) : NULL;
        for (size_t pageIndex = 0; entryCounts != NULL && pageIndex < document->pageCount; pageIndex++) {
            entryCounts[pageIndex] = document->pages[pageIndex].count;
        }
        for (size_t index = 0; index < candidateCount; index++) {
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
                                                       document->pageCount) < 3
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
                break;
            }
            if (!kpp_page_insert(page, c.insertIndex, &marker)) {
                kpp_block_free_contents(&marker);
                break;
            }
        }
        free(entryCounts);
    }
    kpp_builder_free(builder);
    return document;
}

// MARK: - Entry points

KPPDocument *kpp_styled_paragraphs(const char *path, KPLError *error) {
    KPLDocument *pdf = kpl_document_open(path, error);
    if (pdf == NULL) {
        return NULL;
    }
    KPPBuilder *builder = kpp_builder_new();
    if (builder == NULL) {
        kpl_document_close(pdf);
        if (error != NULL) {
            *error = KPL_ERR_MEMORY;
        }
        return NULL;
    }
    size_t pageCount = kpl_document_page_count(pdf);
    for (size_t pageIndex = 0; pageIndex < pageCount; pageIndex++) {
        KPLPage *page = kpl_document_load_page(pdf, pageIndex);
        if (page == NULL) {
            KPLPage empty;
            memset(&empty, 0, sizeof(empty));
            empty.error = KPL_ERR_MEMORY;
            kpp_builder_add_page(builder, &empty);
            continue;
        }
        kpp_builder_add_page(builder, page);
        kpl_page_free(page);
    }
    kpl_document_close(pdf);
    KPPDocument *document = kpp_builder_finish(builder);
    if (document == NULL && error != NULL) {
        *error = KPL_ERR_MEMORY;
    }
    return document;
}

KPLError kpp_page_lines(const KPLPage *page, KPPPage *out) {
    memset(out, 0, sizeof(*out));
    out->error = page->error;
    for (size_t blockIndex = 0; blockIndex < page->blockCount; blockIndex++) {
        const KPLBlock *block = &page->blocks[blockIndex];
        for (size_t index = 0; index < block->lineCount; index++) {
            const KPLLine *line = &page->lines[block->firstLine + index];
            KPPText text = { NULL, 0, 0 };
            if (!kpp_append_line(page, line, &text, NULL, NULL)) {
                free(text.units);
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
                return KPL_ERR_MEMORY;
            }
        }
    }
    return KPL_OK;
}

KPPDocument *kpp_lines(const char *path, KPLError *error) {
    KPLDocument *pdf = kpl_document_open(path, error);
    if (pdf == NULL) {
        return NULL;
    }
    KPPDocument *document = calloc(1, sizeof(KPPDocument));
    size_t pageCount = kpl_document_page_count(pdf);
    if (document == NULL || (pageCount > 0 && (document->pages = calloc(pageCount, sizeof(KPPPage))) == NULL)) {
        free(document);
        kpl_document_close(pdf);
        if (error != NULL) {
            *error = KPL_ERR_MEMORY;
        }
        return NULL;
    }
    document->pageCount = pageCount;
    for (size_t pageIndex = 0; pageIndex < pageCount; pageIndex++) {
        KPLPage *page = kpl_document_load_page(pdf, pageIndex);
        if (page == NULL) {
            document->pages[pageIndex].error = KPL_ERR_MEMORY;
            continue;
        }
        if (kpp_page_lines(page, &document->pages[pageIndex]) != KPL_OK) {
            document->pages[pageIndex].error = KPL_ERR_MEMORY;
        }
        kpl_page_free(page);
    }
    kpl_document_close(pdf);
    return document;
}
