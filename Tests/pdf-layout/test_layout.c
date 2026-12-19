// Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.
//
// Unit tests for KudosPDFLayout's line and block building and for KudosPDFParagraphs, run over pages built by hand
// (no PDF involved), so each requirement can be pinned to exact character boxes.

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "KudosPDFLayout.h"
#include "KudosPDFParagraphs.h"

static int failures = 0;
static int checks = 0;

#define CHECK(condition, ...)                                   \
    do {                                                        \
        checks++;                                               \
        if (!(condition)) {                                     \
            failures++;                                         \
            fprintf(stderr, "FAIL %s:%d: ", __FILE__, __LINE__); \
            fprintf(stderr, __VA_ARGS__);                       \
            fputc('\n', stderr);                                \
        }                                                       \
    } while (0)

static KPLPage *new_page(void) {
    KPLPage *page = calloc(1, sizeof(KPLPage));
    if (page == NULL) {
        abort();
    }
    page->pageBox.x1 = 612.0f;
    page->pageBox.y1 = 792.0f;
    return page;
}

/// Appends `word` one character at a time, each 0.5 em wide, starting at x with the given baseline. Returns the x
/// after the last character.
static float add_text(KPLPage *page, const char *word, float x, float baseline, float size, uint32_t flags) {
    for (const char *cursor = word; *cursor != '\0'; cursor++) {
        KPLChar ch;
        memset(&ch, 0, sizeof(ch));
        ch.code = (uint32_t)(unsigned char)*cursor;
        ch.flags = flags;
        ch.size = size;
        ch.baseline = baseline;
        ch.font = -1;
        ch.box.x0 = x;
        ch.box.x1 = x + size * 0.5f;
        ch.box.y0 = baseline - size * 0.88f;
        ch.box.y1 = baseline + size * 0.25f;
        if (kpl_page_append_char(page, &ch) != KPL_OK) {
            abort();
        }
        x += size * 0.5f;
    }
    return x;
}

static void add_char(KPLPage *page, uint32_t code, KPLRect box, float baseline, float size, uint32_t flags) {
    KPLChar ch;
    memset(&ch, 0, sizeof(ch));
    ch.code = code;
    ch.flags = flags;
    ch.size = size;
    ch.baseline = baseline;
    ch.font = -1;
    ch.box = box;
    if (kpl_page_append_char(page, &ch) != KPL_OK) {
        abort();
    }
}

/// Text of line `index` as ASCII (non-ASCII as '?').
static void line_text(const KPLPage *page, size_t index, char *out, size_t capacity) {
    const KPLLine *line = &page->lines[index];
    size_t length = 0;
    for (size_t c = 0; c < line->charCount && length + 1 < capacity; c++) {
        uint32_t code = page->chars[line->firstChar + c].code;
        out[length++] = code < 0x80 ? (char)code : '?';
    }
    out[length] = '\0';
}

/// A long prose line of about 460 pt (92 characters at 10 pt advance... 0.5 em of 12 pt = 6 pt each, 77 chars).
static const char *const kProse[] = {
    "the boats came in late that evening and the harbour master counted them twice to be sure",
    "of the number, because the fog had rolled over the breakwater and the far lamps were dim",
    "and nobody could see past the second buoy, which bobbed and rang and would not be quiet",
    "while the gulls sat in rows along the railing and watched the water with a great patience",
};

static void test_bad_box_keeps_line_and_measure(void) {
    // Requirement 4: one character whose box has right < left must not wreck the page.
    KPLPage *page = new_page();
    float baseline = 100.0f;
    for (int line = 0; line < 4; line++) {
        float x = add_text(page, kProse[line], 72.0f, baseline, 12.0f, 0);
        if (line == 1) {
            KPLRect bad = { x + 3000.0f, baseline - 10.0f, x - 2000.0f, baseline + 3.0f };
            add_char(page, 'Q', bad, baseline, 12.0f, 0);
        }
        baseline += 14.0f;
    }
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "build failed");
    CHECK(page->lineCount == 4, "expected 4 lines, got %zu", page->lineCount);
    CHECK(page->blockCount == 1, "expected 1 block, got %zu", page->blockCount);
    if (page->lineCount == 4) {
        const KPLLine *line = &page->lines[1];
        CHECK(line->charCount == strlen(kProse[1]) + 1, "the bad character was dropped");
        CHECK(line->box.x1 - line->box.x0 < 612.0f, "the bad box stretched the line to %.1f",
              (double)(line->box.x1 - line->box.x0));
        const KPLChar *bad = &page->chars[line->firstChar + line->charCount - 1];
        CHECK(bad->box.x1 >= bad->box.x0, "the bad box was not repaired");
    }
    kpl_page_free(page);
}

static void test_zero_size_boxes_count(void) {
    // Requirement 2: glyphs whose boxes have no size still belong to their line.
    KPLPage *page = new_page();
    add_text(page, kProse[0], 72.0f, 100.0f, 12.0f, 0);
    float x = 72.0f;
    for (const char *cursor = "zero sized"; *cursor != '\0'; cursor++) {
        KPLRect empty = { x, 114.0f, x, 114.0f };
        add_char(page, (uint32_t)(unsigned char)*cursor, empty, 114.0f, 12.0f, 0);
        x += 6.0f;
    }
    add_text(page, kProse[2], 72.0f, 128.0f, 12.0f, 0);
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "build failed");
    char text[256];
    CHECK(page->lineCount == 3, "expected 3 lines, got %zu", page->lineCount);
    CHECK(page->blockCount == 1, "expected 1 block, got %zu", page->blockCount);
    if (page->lineCount == 3) {
        line_text(page, 1, text, sizeof(text));
        CHECK(strcmp(text, "zero sized") == 0, "middle line was \"%s\"", text);
    }
    kpl_page_free(page);
}

static void test_close_baselines_not_glued(void) {
    // Requirement 5: two text runs whose baselines are 2 pt apart but which the stream draws one after the other at
    // the left margin are two lines, in stream order, never one.
    KPLPage *page = new_page();
    add_text(page, "first run of words at the margin", 72.0f, 100.0f, 12.0f, 0);
    add_text(page, "second run drawn just below it", 72.0f, 102.0f, 12.0f, 0);
    // A line drawn later but placed higher on the page stays after them.
    add_text(page, "a line drawn last but placed at the top", 72.0f, 40.0f, 12.0f, 0);
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "build failed");
    CHECK(page->lineCount == 3, "expected 3 lines, got %zu", page->lineCount);
    char text[256];
    if (page->lineCount == 3) {
        line_text(page, 0, text, sizeof(text));
        CHECK(strncmp(text, "first", 5) == 0, "line 0 was \"%s\"", text);
        line_text(page, 1, text, sizeof(text));
        CHECK(strncmp(text, "second", 6) == 0, "line 1 was \"%s\"", text);
        line_text(page, 2, text, sizeof(text));
        CHECK(strncmp(text, "a line drawn last", 17) == 0, "line 2 was \"%s\"", text);
    }
    kpl_page_free(page);
}

static void test_superscript_stays_in_line(void) {
    KPLPage *page = new_page();
    float x = add_text(page, "a word with a note", 72.0f, 100.0f, 12.0f, 0);
    x = add_text(page, "2", x, 95.0f, 7.0f, 0);
    add_text(page, " and more words after it", x, 100.0f, 12.0f, 0);
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "build failed");
    CHECK(page->lineCount == 1, "expected 1 line, got %zu", page->lineCount);
    if (page->lineCount >= 1) {
        CHECK(fabsf(page->lines[0].baseline - 100.0f) < 0.01f, "baseline moved to %.2f",
              (double)page->lines[0].baseline);
    }
    kpl_page_free(page);
}

static void test_generated_space_is_a_hint(void) {
    // Two words with a real gap but no space character: a space is inserted. A generated line break between two
    // runs on the same baseline with no gap is ignored.
    KPLPage *page = new_page();
    float x = add_text(page, "left", 72.0f, 100.0f, 12.0f, 0);
    x = add_text(page, "right", x + 5.0f, 100.0f, 12.0f, 0);
    KPLRect none = { x, 100.0f, x, 100.0f };
    add_char(page, '\r', none, 100.0f, 12.0f, KPL_CHAR_GENERATED);
    add_char(page, '\n', none, 100.0f, 12.0f, KPL_CHAR_GENERATED);
    add_text(page, "side", x, 100.0f, 12.0f, 0);
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "build failed");
    CHECK(page->lineCount == 1, "expected 1 line, got %zu", page->lineCount);
    char text[256];
    if (page->lineCount == 1) {
        line_text(page, 0, text, sizeof(text));
        CHECK(strcmp(text, "left rightside") == 0, "line was \"%s\"", text);
    }
    kpl_page_free(page);
}

static void test_paragraph_boundaries_from_baselines(void) {
    // Requirement 1 and 3: evenly spaced baselines are one block whatever the glyph boxes say; a larger baseline
    // step starts a new block.
    KPLPage *page = new_page();
    float baseline = 100.0f;
    for (int line = 0; line < 4; line++) {
        float x = 72.0f;
        for (const char *cursor = kProse[line]; *cursor != '\0'; cursor++) {
            // Ink-like boxes that vary wildly from line to line.
            float top = (line % 2) ? baseline - 4.0f : baseline - 16.0f;
            float bottom = (line % 2) ? baseline + 6.0f : baseline;
            KPLRect box = { x, top, x + 6.0f, bottom };
            add_char(page, (uint32_t)(unsigned char)*cursor, box, baseline, 12.0f, 0);
            x += 6.0f;
        }
        baseline += (line == 1) ? 28.0f : 14.0f;
    }
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "build failed");
    CHECK(page->lineCount == 4, "expected 4 lines, got %zu", page->lineCount);
    CHECK(page->blockCount == 2, "expected 2 blocks, got %zu", page->blockCount);
    if (page->blockCount == 2) {
        CHECK(page->blocks[0].lineCount == 2 && page->blocks[1].lineCount == 2, "blocks split %zu/%zu",
              page->blocks[0].lineCount, page->blocks[1].lineCount);
    }
    kpl_page_free(page);
}

static void test_empty_page(void) {
    KPLPage *page = new_page();
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "build failed");
    CHECK(page->lineCount == 0 && page->blockCount == 0, "empty page grew lines");
    KPPBuilder *builder = kpp_builder_new();
    CHECK(kpp_builder_add_page(builder, page) == KPL_OK, "add failed");
    KPPDocument *document = kpp_builder_finish(builder);
    CHECK(document != NULL && document->pageCount == 1 && document->pages[0].count == 0, "empty page gave blocks");
    kpp_document_free(document);
    kpl_page_free(page);
}

static void test_utf16_ranges_and_page_numbers(void) {
    // Paragraph text is UTF-16, and style ranges count UTF-16 units: a character outside the BMP is two units.
    KPLPage *page = new_page();
    float x = add_text(page, "smile ", 72.0f, 100.0f, 12.0f, 0);
    KPLRect box = { x, 90.0f, x + 12.0f, 103.0f };
    add_char(page, 0x1F600, box, 100.0f, 12.0f, 0);
    x += 12.0f;
    x = add_text(page, " then ", x, 100.0f, 12.0f, 0);
    add_text(page, "slanted", x, 100.0f, 12.0f, KPL_CHAR_ITALIC);
    add_text(page, "37", 300.0f, 770.0f, 9.0f, 0);   // a page number in the bottom margin band
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "build failed");
    KPPBuilder *builder = kpp_builder_new();
    CHECK(kpp_builder_add_page(builder, page) == KPL_OK, "add failed");
    KPPDocument *document = kpp_builder_finish(builder);
    CHECK(document != NULL && document->pageCount == 1, "no document");
    if (document != NULL && document->pageCount == 1) {
        const KPPPage *out = &document->pages[0];
        CHECK(out->count == 1, "expected 1 paragraph (page number skipped), got %zu", out->count);
        if (out->count >= 1) {
            const KPPBlock *block = &out->blocks[0];
            // "smile " (6) + surrogate pair (2) + " then " (6) + "slanted" (7) = 21 units
            CHECK(block->length == 21, "length %zu", block->length);
            CHECK(block->length >= 8 && block->text[6] == 0xD83D && block->text[7] == 0xDE00, "surrogates wrong");
            CHECK(block->italicCount == 1 && block->italic[0].location == 14 && block->italic[0].length == 7,
                  "italic range wrong");
        }
    }
    kpp_document_free(document);
    kpl_page_free(page);
}

static void test_gaps_measured_between_advances(void) {
    // Finding 5: narrow ink inside a wider advance ("i", "l", kana) must not read as word gaps. Each letter's ink is
    // 2 pt wide in a 6 pt advance, so ink boxes are 4 pt apart, more than the 3.6 pt word-gap threshold; the
    // advances touch. A real 6 pt gap between advances is a word space.
    KPLPage *page = new_page();
    const char *words[] = { "illicit", "lilt" };
    float x = 72.0f;
    for (int word = 0; word < 2; word++) {
        for (const char *cursor = words[word]; *cursor != '\0'; cursor++) {
            KPLRect ink = { x + 2.0f, 89.44f, x + 4.0f, 103.0f };
            KPLChar ch;
            memset(&ch, 0, sizeof(ch));
            ch.code = (uint32_t)(unsigned char)*cursor;
            ch.size = 12.0f;
            ch.baseline = 100.0f;
            ch.font = -1;
            ch.box = ink;
            ch.advanceX0 = x;
            ch.advanceX1 = x + 6.0f;
            if (kpl_page_append_char(page, &ch) != KPL_OK) {
                abort();
            }
            x += 6.0f;
        }
        x += 6.0f;
    }
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "build failed");
    char text[256];
    if (page->lineCount == 1) {
        line_text(page, 0, text, sizeof(text));
        CHECK(strcmp(text, "illicit lilt") == 0, "line was \"%s\"", text);
    } else {
        CHECK(0, "expected 1 line, got %zu", page->lineCount);
    }
    kpl_page_free(page);
}

static void test_cjk_takes_no_spaces(void) {
    // Finding 5: between two Han or kana characters no space is put, even where PDFium hints one or the gap is
    // wide; between a Han character and a Latin word the usual rules hold.
    KPLPage *page = new_page();
    const uint32_t codes[] = { 0x706F, 0x53F0, 0x5B88, 0x306F };
    float x = 72.0f;
    for (int index = 0; index < 4; index++) {
        if (index == 2) {
            KPLRect none = { x, 100.0f, x, 100.0f };
            add_char(page, ' ', none, 100.0f, 12.0f, KPL_CHAR_GENERATED);
            x += 5.0f;
        }
        KPLRect box = { x + 3.0f, 89.44f, x + 9.0f, 103.0f };
        add_char(page, codes[index], box, 100.0f, 12.0f, 0);
        x += 12.0f;
    }
    add_text(page, "Kudos", x + 4.0f, 100.0f, 12.0f, 0);
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "build failed");
    CHECK(page->lineCount == 1, "expected 1 line, got %zu", page->lineCount);
    if (page->lineCount == 1) {
        const KPLLine *line = &page->lines[0];
        CHECK(line->charCount == 10, "expected 4 + space + 5 characters, got %zu", line->charCount);
        CHECK(line->charCount == 10 && page->chars[line->firstChar + 4].code == ' ', "no space before the Latin word");
    }
    kpl_page_free(page);
}

static void test_right_to_left_lines(void) {
    // Finding 3: Hebrew in logical order, each letter left of the one before, is one line per baseline; a right
    // aligned paragraph whose last line is short stays one block, and the line is marked right-to-left.
    KPLPage *page = new_page();
    float baseline = 100.0f;
    for (int line = 0; line < 3; line++) {
        float right = 540.0f;
        int letters = line == 2 ? 20 : 60;
        for (int index = 0; index < letters; index++) {
            uint32_t code = (index % 7 == 6) ? ' ' : (uint32_t)(0x05D0 + index % 27);
            KPLRect box = { right - 6.0f, baseline - 10.56f, right, baseline + 3.0f };
            add_char(page, code, box, baseline, 12.0f, 0);
            right -= 6.0f;
        }
        baseline += 14.0f;
    }
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "build failed");
    CHECK(page->lineCount == 3, "expected 3 lines, got %zu", page->lineCount);
    CHECK(page->blockCount == 1, "expected 1 block, got %zu", page->blockCount);
    if (page->lineCount == 3) {
        CHECK(page->lines[0].rtl && page->lines[2].rtl, "lines not marked right-to-left");
        CHECK(page->lines[0].charCount == 60 && page->chars[page->lines[0].firstChar].code == 0x05D0,
              "logical order lost");
        CHECK(fabsf(page->lines[2].box.x1 - 540.0f) < 0.01f && fabsf(page->lines[2].box.x0 - 420.0f) < 0.01f,
              "short last line measured wrong: %.1f-%.1f", (double)page->lines[2].box.x0,
              (double)page->lines[2].box.x1);
    }
    kpl_page_free(page);
}

static void test_letter_spaced_words(void) {
    // Finding 6: letters 3 pt apart (tracking) with PDFium's space hint between every pair: the words stay whole and
    // only the wider gaps between words become spaces.
    KPLPage *page = new_page();
    const char *words[] = { "the", "lantern", "keeper", "walked" };
    float x = 72.0f;
    for (int word = 0; word < 4; word++) {
        for (const char *cursor = words[word]; *cursor != '\0'; cursor++) {
            if (cursor != words[word]) {
                KPLRect none = { x, 100.0f, x, 100.0f };
                add_char(page, ' ', none, 100.0f, 12.0f, KPL_CHAR_GENERATED);
            }
            char letter[2] = { *cursor, '\0' };
            x = add_text(page, letter, x, 100.0f, 12.0f, 0) + 3.0f;
        }
        x += 6.0f;
    }
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "build failed");
    char text[256];
    if (page->lineCount == 1) {
        line_text(page, 0, text, sizeof(text));
        CHECK(strcmp(text, "the lantern keeper walked") == 0, "line was \"%s\"", text);
    } else {
        CHECK(0, "expected 1 line, got %zu", page->lineCount);
    }
    kpl_page_free(page);
}

/// Glyphs drawn after their line into gaps left for them are put back in place one at a time. A pathological page
/// with tens of thousands of them on one baseline must stay fast (it took seconds when every put-back scanned and
/// shifted the whole line), and must lose no letters.
static void test_many_put_back_glyphs_stay_fast(void) {
    KPLPage *page = new_page();
    const size_t pairs = 30000;
    const float size = 2.0f;
    const float advance = size * 0.5f;
    for (size_t index = 0; index < pairs; index++) {
        add_char(page, 'a', (KPLRect){ 10.0f + 2.0f * advance * (float)index, 99.0f,
                                       10.0f + 2.0f * advance * (float)index + advance, 101.0f }, 100.0f, size, 0);
    }
    for (size_t index = 0; index < pairs; index++) {
        add_char(page, 'b', (KPLRect){ 10.0f + advance + 2.0f * advance * (float)index, 99.0f,
                                       10.0f + 2.0f * advance * (float)(index + 1), 101.0f }, 100.0f, size, 0);
    }
    clock_t start = clock();
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "put-back glyphs: layout failed");
    double seconds = (double)(clock() - start) / CLOCKS_PER_SEC;
    CHECK(seconds < 2.0, "put-back glyphs: layout took %.2f s", seconds);
    size_t letters = 0;
    for (size_t index = 0; index < page->charCount; index++) {
        letters += page->chars[index].code == 'a' || page->chars[index].code == 'b';
    }
    CHECK(letters == 2 * pairs, "put-back glyphs: %zu of %zu letters kept", letters, 2 * pairs);
    kpl_page_free(page);
}

/// Two-column fragments: a left column of three lines, then on the baseline of its last line a right column's first
/// line, then two more right-column lines below it. `space` puts a space glyph at the end of the shared baseline's
/// left part, before the gutter: 1 a word space (as word processors draw at a line's end), 2 one stretched across
/// the whole gap. `breakHint` puts PDFium's line break (generated "\r\n") before the right column's first line.
static KPLPage *two_column_page(int space, int breakHint) {
    KPLPage *page = new_page();
    add_text(page, "left column line one", 72.0f, 100.0f, 12.0f, 0);
    add_text(page, "left column line two", 72.0f, 114.0f, 12.0f, 0);
    float x = add_text(page, "left column end", 72.0f, 128.0f, 12.0f, 0);
    if (space == 1) {
        add_text(page, " ", x, 128.0f, 12.0f, 0);
    } else if (space == 2) {
        add_char(page, ' ', (KPLRect){ x, 128.0f - 10.56f, 330.0f, 128.0f + 3.0f }, 128.0f, 12.0f, 0);  // 14 em
    }
    if (breakHint) {
        add_text(page, "\r\n", 0.0f, 128.0f, 12.0f, KPL_CHAR_GENERATED);
    }
    add_text(page, "right column top", 330.0f, 128.0f, 12.0f, 0);
    add_text(page, "right column two", 330.0f, 142.0f, 12.0f, 0);
    add_text(page, "right column end", 330.0f, 156.0f, 12.0f, 0);
    return page;
}

static size_t layout_line_count(KPLPage *page) {
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "layout failed");
    size_t count = page->lineCount;
    kpl_page_free(page);
    return count;
}

static void test_column_gutter_needs_evidence_and_no_space_glyph(void) {
    // A wide gap with a column on both sides of it and nothing running across it is a gutter.
    size_t lines = layout_line_count(two_column_page(0, 0));
    CHECK(lines == 6, "gutter: expected the shared baseline split into 2 lines, got %zu lines", lines);
    // The left part ends with a drawn word space (Word draws one at the end of every line): the gap is still empty,
    // so still a gutter, with or without PDFium's line-break hint.
    lines = layout_line_count(two_column_page(1, 0));
    CHECK(lines == 6, "gutter: a trailing space glyph before the gutter glued the columns (%zu lines)", lines);
    lines = layout_line_count(two_column_page(1, 1));
    CHECK(lines == 6, "gutter: a trailing space glyph hid the line-break hint (%zu lines)", lines);
    // A space glyph the PDF stretched across the whole gap (a justified line): one line.
    lines = layout_line_count(two_column_page(2, 0));
    CHECK(lines == 5, "gutter: a gap filled by a space glyph split its line (%zu lines)", lines);
    // A wide gap with a line below running across it (a tab in a script, a stretched justified line): one line.
    KPLPage *page = new_page();
    add_text(page, "JOHN:", 72.0f, 300.0f, 12.0f, 0);
    add_text(page, "I told you not to come back here.", 144.0f, 300.0f, 12.0f, 0);
    add_text(page, "MARY: And I told you I would anyway.", 72.0f, 314.0f, 12.0f, 0);
    lines = layout_line_count(page);
    CHECK(lines == 2, "gutter: a tab gap with a line across it below split its line (%zu lines)", lines);
    // A wide gap with no neighbours at all, mid-page and between words: no evidence of a column, one line.
    page = new_page();
    add_text(page, "Chapter One", 72.0f, 400.0f, 12.0f, 0);
    add_text(page, "The House", 400.0f, 400.0f, 12.0f, 0);
    lines = layout_line_count(page);
    CHECK(lines == 1, "gutter: a lone wide gap split its line (%zu lines)", lines);
}

/// Running heads and feet: a head and its page number set with a tab (a wide gap, no space glyph), standing apart from
/// the body in the margin. The number must come apart from the head, as must two heads standing apart in the outer
/// margin band; a line close to the body (as a justified line drawn a word at a time can look) stays whole.
static void test_running_heads_split(void) {
    static const char *const body[] = { "the boats came in late that evening and the harbour master counted",
                                        "them twice to be sure of the number because the fog had rolled in" };
    struct {
        const char *left;
        const char *right;
        float baseline;  // of the head; the body starts at 100 (or ends at 692 for a foot)
        int foot;
        size_t lines;    // expected line count
    } cases[] = {
        { "CHAPTER ONE", "17", 60.0f, 0, 4 },          // number after the head, apart (inside 12 %, below 6.5 %)
        { "18", "THE LANTERNS", 60.0f, 0, 4 },         // number before the head
        { "Jane Author", "19", 740.0f, 1, 4 },         // a foot with its number
        { "Preface", "xii", 40.0f, 0, 4 },             // a roman page number, in the outer margin band
        { "Jane Author", "The Lanterns", 40.0f, 0, 4 },  // no number, but apart in the outer margin band
        { "18", "THE LANTERNS", 86.0f, 0, 3 },         // one line above the body: not apart, one line
        { "Preface", "xii", 60.0f, 0, 3 },             // roman numerals are not read ("vi" may be a word)
        { "Jane Author", "The Lanterns", 60.0f, 0, 3 },  // no number and below the outer band: no evidence
        { "Jane Author", "The Lanterns", 86.0f, 0, 3 },  // no number and close to the body: no evidence, one line
        { "Chapter Two", "civil", 86.0f, 0, 3 },       // not a page number
    };
    for (size_t index = 0; index < sizeof(cases) / sizeof(cases[0]); index++) {
        KPLPage *page = new_page();
        float top = cases[index].foot ? 678.0f : 100.0f;
        if (cases[index].foot) {
            add_text(page, body[0], 72.0f, top, 12.0f, 0);
            add_text(page, body[1], 72.0f, top + 14.0f, 12.0f, 0);
        }
        add_text(page, cases[index].left, 72.0f, cases[index].baseline, 10.0f, 0);
        add_text(page, cases[index].right, 480.0f, cases[index].baseline, 10.0f, 0);
        if (!cases[index].foot) {
            add_text(page, body[0], 72.0f, top, 12.0f, 0);
            add_text(page, body[1], 72.0f, top + 14.0f, 12.0f, 0);
        }
        size_t lines = layout_line_count(page);
        CHECK(lines == cases[index].lines, "running heads: \"%s\" / \"%s\" at %.0f gave %zu lines, expected %zu",
              cases[index].left, cases[index].right, (double)cases[index].baseline, lines, cases[index].lines);
    }
    // A contents list is set on tab stops too; its first and last lines are the page's edges, but the list's other
    // lines show the tab stops, so none is split from its page number.
    KPLPage *page = new_page();
    static const char *const titles[] = { "Chapter One", "Chapter Two", "Chapter Three", "Epilogue" };
    static const char *const numbers[] = { "5", "17", "29", "41" };
    for (int row = 0; row < 4; row++) {
        add_text(page, titles[row], 72.0f, 60.0f + 20.0f * (float)row, 12.0f, 0);
        add_text(page, numbers[row], 530.0f, 60.0f + 20.0f * (float)row, 12.0f, 0);
    }
    size_t lines = layout_line_count(page);
    CHECK(lines == 4, "running heads: a contents list split from its page numbers (%zu lines)", lines);
}

/// Adds the words of a line one at a time at the x positions given (a line justified by positioning, no space
/// glyphs); `spaces` draws a space glyph of natural width after each word but the last (a line justified by word
/// spacing, which PDFium reports with each space at its natural width).
static void add_spread_line(KPLPage *page, const char *const *words, const float *xs, size_t count, float baseline,
                            float size, int spaces) {
    for (size_t index = 0; index < count; index++) {
        float x = add_text(page, words[index], xs[index], baseline, size, 0);
        if (spaces && index + 1 < count) {
            add_text(page, " ", x, baseline, size, 0);
        }
    }
}

/// Whether the page's text, read line by line, holds every one of `words` in order (none lost or reordered).
static int words_in_order(const KPLPage *page, const char *const *words, size_t count) {
    char all[4096];
    size_t length = 0;
    for (size_t index = 0; index < page->lineCount && length + 2 < sizeof(all); index++) {
        line_text(page, index, all + length, sizeof(all) - length - 1);
        length += strlen(all + length);
        all[length++] = '\n';
        all[length] = '\0';
    }
    const char *cursor = all;
    for (size_t index = 0; index < count; index++) {
        const char *found = strstr(cursor, words[index]);
        if (found == NULL) {
            return 0;
        }
        cursor = found + strlen(words[index]);
    }
    return 1;
}

/// The page's edge lines that are body text, not running heads: a justified top or bottom line drawn a word at a time
/// with a number at one end, a footnote whose number stands a little apart from its text, a heading set with a tab,
/// and a line justified by word spacing. Each stays one line, so no number comes apart to be dropped as a page
/// number.
static void test_edge_body_lines_stay_whole(void) {
    static const char *const body[] = { "the boats came in late that evening and the harbour master counted",
                                        "them twice to be sure of the number because the fog had rolled in" };
    static const char *const age[] = { "at", "the", "age", "of", "12" };
    static const float ageXs[] = { 72.0f, 150.0f, 250.0f, 350.0f, 525.0f };
    static const char *const year[] = { "12", "was", "the", "year", "everything" };
    static const float yearXs[] = { 72.0f, 150.0f, 250.0f, 350.0f, 470.0f };
    struct {
        const char *what;
        const char *const *words;
        const float *xs;
        size_t count;
        float baseline;
        float size;
        int foot;
        int spaces;
    } cases[] = {
        { "justified foot line, under the body", age, ageXs, 5, 706.0f, 12.0f, 1, 0 },
        { "justified foot line, apart in the outer band", age, ageXs, 5, 750.0f, 12.0f, 1, 0 },
        { "justified head line, over the body", year, yearXs, 5, 86.0f, 12.0f, 0, 0 },
        { "justified head line, apart in the outer band", year, yearXs, 5, 40.0f, 12.0f, 0, 0 },
    };
    for (size_t index = 0; index < sizeof(cases) / sizeof(cases[0]); index++) {
        KPLPage *page = new_page();
        if (cases[index].foot) {
            add_text(page, body[0], 72.0f, 678.0f, 12.0f, 0);
            add_text(page, body[1], 72.0f, 692.0f, 12.0f, 0);
        }
        add_spread_line(page, cases[index].words, cases[index].xs, cases[index].count, cases[index].baseline,
                        cases[index].size, cases[index].spaces);
        if (!cases[index].foot) {
            add_text(page, body[0], 72.0f, 100.0f, 12.0f, 0);
            add_text(page, body[1], 72.0f, 114.0f, 12.0f, 0);
        }
        CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "edge body lines: layout failed");
        CHECK(page->lineCount == 3, "edge body lines: %s gave %zu lines, expected 3", cases[index].what,
              page->lineCount);
        CHECK(words_in_order(page, cases[index].words, cases[index].count), "edge body lines: %s lost a word",
              cases[index].what);
        kpl_page_free(page);
    }
    // A footnote at the foot of the page, its number 2.8 em before its text, apart from the body in the outer band.
    KPLPage *page = new_page();
    add_text(page, body[0], 72.0f, 678.0f, 12.0f, 0);
    add_text(page, body[1], 72.0f, 692.0f, 12.0f, 0);
    add_text(page, "3", 72.0f, 756.0f, 9.0f, 0);
    add_text(page, "See the parish records for the full count.", 102.0f, 756.0f, 9.0f, 0);
    size_t lines = layout_line_count(page);
    CHECK(lines == 3, "edge body lines: a footnote split from its number (%zu lines)", lines);
    // Headings set with a tab, apart from the body below but under the outer band, with no page number on a side.
    static const char *const headings[][2] = { { "Chapter 3", "The Fall" }, { "Part II", "The Return of the Keeper" },
                                               { "vi", "See the parish records" } };
    for (size_t index = 0; index < 3; index++) {
        page = new_page();
        add_text(page, headings[index][0], 72.0f, 62.0f, 14.0f, 0);
        add_text(page, headings[index][1], 192.0f, 62.0f, 14.0f, 0);
        add_text(page, body[0], 72.0f, 110.0f, 12.0f, 0);
        add_text(page, body[1], 72.0f, 124.0f, 12.0f, 0);
        lines = layout_line_count(page);
        CHECK(lines == 3, "edge body lines: heading \"%s\" split (%zu lines)", headings[index][0], lines);
    }
    // A line justified by word spacing (a space glyph of natural width after each word, then the stretch), apart
    // from the body in the outer band, with a number at its end: its word spaces are all as wide, so it is one line.
    static const char *const stretched[] = { "then", "in", "1984" };
    static const float stretchedXs[] = { 72.0f, 216.0f, 348.0f };  // each word space 6 + 114 pt
    page = new_page();
    add_text(page, body[0], 72.0f, 678.0f, 12.0f, 0);
    add_text(page, body[1], 72.0f, 692.0f, 12.0f, 0);
    add_spread_line(page, stretched, stretchedXs, 3, 750.0f, 12.0f, 1);
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "edge body lines: layout failed");
    CHECK(page->lineCount == 3, "edge body lines: a line stretched by word spacing split (%zu lines)", page->lineCount);
    CHECK(words_in_order(page, stretched, 3), "edge body lines: a stretched line lost a word");
    kpl_page_free(page);
}

/// Columns drawn row by row (each baseline's left line, then its right line) are split at the gutter on every row
/// where both columns are justified, also where the right column starts lower; a block on tab stops drawn the same
/// way (names, then speech) is not, nor is verse with a wide caesura (its first halves end ragged). Ragged-right
/// columns drawn row by row cannot be told from such verse, so they stay whole (a known limit).
static void test_row_major_columns_split(void) {
    for (int offset = 0; offset <= 3; offset += 3) {
        KPLPage *page = new_page();
        for (int row = 0; row < 8; row++) {
            float baseline = 100.0f + 14.0f * (float)row;
            add_text(page, "a left column line of prose here", 72.0f, baseline, 12.0f, 0);
            if (row >= offset) {
                add_text(page, "and the right column line too", 330.0f, baseline, 12.0f, 0);
            }
        }
        size_t lines = layout_line_count(page);
        size_t expected = 8 + (size_t)(8 - offset);
        CHECK(lines == expected, "row major: offset %d gave %zu lines, expected %zu", offset, lines, expected);
    }
    KPLPage *page = new_page();
    static const char *const names[] = { "JOHN:", "MARY:", "JOHN:", "MARY:" };
    static const char *const speech[] = { "I told you not to come back here.", "And I told you I would anyway.",
                                          "Then we are both stubborn.", "We always were, the two of us." };
    for (int row = 0; row < 4; row++) {
        add_text(page, names[row], 72.0f, 300.0f + 14.0f * (float)row, 12.0f, 0);
        add_text(page, speech[row], 144.0f, 300.0f + 14.0f * (float)row, 12.0f, 0);
    }
    size_t lines = layout_line_count(page);
    CHECK(lines == 4, "row major: dialogue on a tab stop split at the tab (%zu lines)", lines);
    // Verse with a caesura, both halves wider than a column's least width, in the middle of the page and between
    // paragraphs of prose: each line stays whole.
    static const char *const halves[][2] = {
        { "Over the whale-road the ship went,", "under the gannet's bath the oar bent," },
        { "salt on the steering-oar shining,", "ice on the long ropes twining," },
        { "the keeper of lanterns waiting,", "his long count never abating," },
        { "forty he named them at evening,", "thirty and nine by the morning." },
    };
    for (int prose = 0; prose <= 1; prose++) {
        page = new_page();
        float top = prose ? 330.0f : 300.0f;
        if (prose) {
            add_text(page, kProse[0], 72.0f, 286.0f, 12.0f, 0);
            add_text(page, kProse[1], 72.0f, 300.0f, 12.0f, 0);
        }
        for (int row = 0; row < 4; row++) {
            add_text(page, halves[row][0], 92.0f, top + 14.0f * (float)row, 12.0f, 0);
            add_text(page, halves[row][1], 320.0f, top + 14.0f * (float)row, 12.0f, 0);
        }
        if (prose) {
            add_text(page, kProse[2], 72.0f, top + 86.0f, 12.0f, 0);
            add_text(page, kProse[3], 72.0f, top + 100.0f, 12.0f, 0);
        }
        lines = layout_line_count(page);
        CHECK(lines == (prose ? 8u : 4u), "row major: verse with a wide caesura split (%zu lines, prose %d)", lines,
              prose);
    }
    // Ragged-right columns drawn row by row: kept whole (known limit, see REVIEW-LATER).
    static const char *const ragged[] = { "a left column line of prose", "and a longer left column line here",
                                          "short left line", "a left column line of middling size" };
    page = new_page();
    for (int row = 0; row < 4; row++) {
        add_text(page, ragged[row], 72.0f, 500.0f + 14.0f * (float)row, 12.0f, 0);
        add_text(page, "and the right column line too", 330.0f, 500.0f + 14.0f * (float)row, 12.0f, 0);
    }
    lines = layout_line_count(page);
    CHECK(lines == 4, "row major: ragged columns drawn row by row expected kept whole (%zu lines)", lines);
}

/// Thousands of wide gaps on one baseline, the text after each on that baseline too (each word, then a word on a
/// far baseline, as a stream can draw them): the runs on the gap's own baseline count toward the limit on runs
/// looked at, so the page stays linear.
static void test_crowded_baseline_stays_fast(void) {
    KPLPage *page = new_page();
    const size_t words = 100000;
    page->pageBox.x1 = 60.0f * (float)words + 100.0f;
    for (size_t index = 0; index < words; index++) {
        float x = 10.0f + 60.0f * (float)index;
        add_text(page, "a", x, 100.0f, 12.0f, 0);
        add_text(page, "b", x + 40.0f, 100.0f, 12.0f, 0);
        add_text(page, "c", x, 700.0f, 12.0f, 0);
    }
    clock_t start = clock();
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "crowded baseline: layout failed");
    double seconds = (double)(clock() - start) / CLOCKS_PER_SEC;
    CHECK(seconds < 2.0, "crowded baseline: layout took %.2f s", seconds);
    size_t letters = 0;
    for (size_t index = 0; index < page->charCount; index++) {
        letters += page->chars[index].code >= 'a' && page->chars[index].code <= 'c';
    }
    CHECK(letters == 3 * words, "crowded baseline: %zu of %zu letters kept", letters, 3 * words);
    kpl_page_free(page);
}

static void test_internal_marks_never_reach_callers(void) {
    // A drop cap "I" with a space glyph after it, beside lines that start with a space glyph: the marks that carry
    // that whitespace to the drop-cap join are cleared before the page is handed back.
    KPLPage *page = new_page();
    // (An initial three lines tall: its capital height, 0.7 of its size, reaches the first line's capitals.)
    add_char(page, 'I', (KPLRect){ 72.0f, 82.0f, 83.0f, 141.0f }, 128.0f, 52.0f, 0);
    add_char(page, ' ', (KPLRect){ 83.0f, 82.0f, 93.0f, 141.0f }, 128.0f, 52.0f, 0);
    add_text(page, " was born in a small house at the edge of the marsh", 86.0f, 100.0f, 12.0f, 0);
    add_text(page, "where the reeds grew taller than a man", 86.0f, 114.0f, 12.0f, 0);
    add_text(page, "and the water never quite froze in winter", 86.0f, 128.0f, 12.0f, 0);
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "marks: layout failed");
    char text[128];
    if (page->lineCount > 0) {
        line_text(page, 0, text, sizeof(text));
        CHECK(strncmp(text, "I was born", 10) == 0, "marks: drop cap word joined as \"%s\"", text);
    }
    const uint32_t publicFlags = KPL_CHAR_ITALIC | KPL_CHAR_BOLD | KPL_CHAR_DRAWN_BOLD | KPL_CHAR_GENERATED
        | KPL_CHAR_BOX_REPAIRED | KPL_CHAR_ROTATED;
    int leaked = 0;
    for (size_t index = 0; index < page->charCount; index++) {
        leaked |= (page->chars[index].flags & ~publicFlags) != 0;
    }
    CHECK(!leaked, "marks: an internal flag reached the caller");
    kpl_page_free(page);
}

static void test_leading_spaces_stay_fast(void) {
    // A line of many spaces and then many letters: each letter's drop cap check steps over the spaces once per line.
    KPLPage *page = new_page();
    const size_t count = 40000;
    page->pageBox.x1 = 10.0f * (float)count + 100.0f;
    float x = 10.0f;
    for (size_t index = 0; index < count; index++) {
        add_char(page, ' ', (KPLRect){ x, 89.4f, x + 3.0f, 103.0f }, 100.0f, 12.0f, 0);
        x += 3.0f;
    }
    for (size_t index = 0; index < count; index++) {
        add_char(page, 'a' + (uint32_t)(index % 26), (KPLRect){ x, 89.4f, x + 6.0f, 103.0f }, 100.0f, 12.0f, 0);
        x += 6.0f;
    }
    clock_t start = clock();
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "leading spaces: layout failed");
    double seconds = (double)(clock() - start) / CLOCKS_PER_SEC;
    CHECK(seconds < 1.0, "leading spaces: layout took %.2f s", seconds);
    kpl_page_free(page);
}

static void test_right_to_left_brackets_mirror(void) {
    // Hebrew in logical order, letters running leftward: the glyph drawn for an opening bracket there is ")" and
    // reads as "("; a bracket around a left-to-right number keeps the pair it encloses the right way round.
    KPLPage *page = new_page();
    const uint32_t codes[] = { 0x05D0, 0x05D1, ' ', ')', 0x05D2, 0x05D3, '(', ' ', 0x00BB, 0x05D4, 0x00AB, ' ', ')' };
    float right = 540.0f;
    for (size_t index = 0; index < sizeof(codes) / sizeof(codes[0]); index++) {
        add_char(page, codes[index], (KPLRect){ right - 6.0f, 89.4f, right, 103.0f }, 100.0f, 12.0f, 0);
        right -= 6.0f;
    }
    // "(1990)" after it: the digits run left to right inside the right-to-left line.
    const uint32_t number[] = { '1', '9', '9', '0' };
    for (size_t index = 0; index < 4; index++) {
        add_char(page, number[index], (KPLRect){ right - 24.0f + 6.0f * (float)index, 89.4f,
                                                 right - 18.0f + 6.0f * (float)index, 103.0f }, 100.0f, 12.0f, 0);
    }
    right -= 24.0f;
    add_char(page, '(', (KPLRect){ right - 6.0f, 89.4f, right, 103.0f }, 100.0f, 12.0f, 0);
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "brackets: layout failed");
    CHECK(page->lineCount == 1 && page->lines[0].rtl, "brackets: expected one right-to-left line");
    if (page->lineCount == 1) {
        uint32_t seen[32];
        size_t count = 0;
        for (size_t index = 0; index < page->lines[0].charCount && count < 32; index++) {
            uint32_t code = page->chars[page->lines[0].firstChar + index].code;
            if (code != ' ') {
                seen[count++] = code;
            }
        }
        const uint32_t expected[] = { 0x05D0, 0x05D1, '(', 0x05D2, 0x05D3, ')', 0x00AB, 0x05D4, 0x00BB, '(',
                                      '1', '9', '9', '0', ')' };
        int same = count == sizeof(expected) / sizeof(expected[0]);
        for (size_t index = 0; same && index < count; index++) {
            same = seen[index] == expected[index];
        }
        CHECK(same, "brackets: right-to-left brackets not mirrored to reading order");
    }
    kpl_page_free(page);
}

static void test_right_to_left_brackets_as_meant_stay(void) {
    // Most writers map a right-to-left bracket back to the character meant: the page's brackets already pair up in
    // reading order, so none may be swapped, though each sits where a mirrored glyph would.
    KPLPage *page = new_page();
    const uint32_t codes[] = { 0x05D0, 0x05D1, ' ', '(', 0x05D2, 0x05D3, ')', ' ', '[', 0x05D4, ']' };
    float right = 540.0f;
    for (size_t index = 0; index < sizeof(codes) / sizeof(codes[0]); index++) {
        add_char(page, codes[index], (KPLRect){ right - 6.0f, 89.4f, right, 103.0f }, 100.0f, 12.0f, 0);
        right -= 6.0f;
    }
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "brackets as meant: layout failed");
    CHECK(page->lineCount == 1 && page->lines[0].rtl, "brackets as meant: expected one right-to-left line");
    if (page->lineCount == 1) {
        uint32_t seen[32];
        size_t count = 0;
        for (size_t index = 0; index < page->lines[0].charCount && count < 32; index++) {
            uint32_t code = page->chars[page->lines[0].firstChar + index].code;
            if (code != ' ') {
                seen[count++] = code;
            }
        }
        const uint32_t expected[] = { 0x05D0, 0x05D1, '(', 0x05D2, 0x05D3, ')', '[', 0x05D4, ']' };
        int same = count == sizeof(expected) / sizeof(expected[0]);
        for (size_t index = 0; same && index < count; index++) {
            same = seen[index] == expected[index];
        }
        CHECK(same, "brackets as meant: brackets already in reading order were swapped");
    }
    kpl_page_free(page);
}

static void test_right_to_left_brackets_across_lines(void) {
    // A bracket pair that wraps: the drawn glyphs ")" on the first line and "(" on the second pair up only once each
    // is swapped, though each line alone holds a lone bracket.
    KPLPage *page = new_page();
    const uint32_t first[] = { 0x05D0, 0x05D1, ' ', ')', 0x05D2, 0x05D3, ' ', 0x05D4, 0x05D5 };
    const uint32_t second[] = { 0x05D6, 0x05D7, '(', ' ', 0x05D8, 0x05D9 };
    float right = 540.0f;
    for (size_t index = 0; index < sizeof(first) / sizeof(first[0]); index++) {
        add_char(page, first[index], (KPLRect){ right - 6.0f, 89.4f, right, 103.0f }, 100.0f, 12.0f, 0);
        right -= 6.0f;
    }
    right = 540.0f;
    for (size_t index = 0; index < sizeof(second) / sizeof(second[0]); index++) {
        add_char(page, second[index], (KPLRect){ right - 6.0f, 103.4f, right, 117.0f }, 114.0f, 12.0f, 0);
        right -= 6.0f;
    }
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "brackets across lines: layout failed");
    CHECK(page->lineCount == 2, "brackets across lines: expected two lines");
    if (page->lineCount == 2) {
        int opens = 0, closes = 0;
        for (size_t index = 0; index < page->lines[0].charCount; index++) {
            opens += page->chars[page->lines[0].firstChar + index].code == '(';
        }
        for (size_t index = 0; index < page->lines[1].charCount; index++) {
            closes += page->chars[page->lines[1].firstChar + index].code == ')';
        }
        CHECK(opens == 1 && closes == 1, "brackets across lines: a wrapped pair was not read in reading order");
    }
    kpl_page_free(page);
}

static void add_rtl_line(KPLPage *page, const uint32_t *codes, size_t count, float baseline) {
    float right = 540.0f;
    for (size_t index = 0; index < count; index++) {
        add_char(page, codes[index], (KPLRect){ right - 6.0f, baseline - 10.6f, right, baseline + 3.0f }, baseline,
                 12.0f, 0);
        right -= 6.0f;
    }
}

static size_t bracket_index(const KPLPage *page, size_t line, uint32_t code) {
    for (size_t index = 0; index < page->lines[line].charCount; index++) {
        if (page->chars[page->lines[line].firstChar + index].code == code) {
            return index;
        }
    }
    return SIZE_MAX;
}

static void test_right_to_left_lone_bracket_not_paired_across_lines(void) {
    // A page drawn mirrored: a pair on one line, a list mark's lone bracket on the next, then a pair that wraps. The
    // list mark must not pair with the wrapped pair's first half (which would vote for reading as given), so the
    // page still reads as drawn: the one-line pair and the wrapped pair are swapped, the lone mark keeps its code.
    KPLPage *page = new_page();
    const uint32_t pair[] = { 0x05D0, 0x05D1, ' ', ')', 0x05D2, 0x05D3, '(', ' ', 0x05D4, 0x05D5 };
    const uint32_t mark[] = { 0x05D0, '(', ' ', 0x05D4, 0x05D5, ' ', 0x05D6 };
    const uint32_t opens[] = { 0x05D6, 0x05D7, ' ', 0x05D8, ' ', ')', 0x05D9, 0x05DB };
    const uint32_t closes[] = { 0x05DC, 0x05DE, '(', ' ', 0x05E0, 0x05E1 };
    add_rtl_line(page, pair, sizeof(pair) / sizeof(pair[0]), 100.0f);
    add_rtl_line(page, mark, sizeof(mark) / sizeof(mark[0]), 114.0f);
    add_rtl_line(page, opens, sizeof(opens) / sizeof(opens[0]), 128.0f);
    add_rtl_line(page, closes, sizeof(closes) / sizeof(closes[0]), 142.0f);
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "lone bracket: layout failed");
    CHECK(page->lineCount == 4, "lone bracket: expected four lines");
    if (page->lineCount == 4) {
        CHECK(bracket_index(page, 0, '(') < bracket_index(page, 0, ')'), "lone bracket: one-line pair not swapped");
        CHECK(bracket_index(page, 1, '(') != SIZE_MAX, "lone bracket: a list mark's lone bracket was changed");
        CHECK(bracket_index(page, 2, '(') != SIZE_MAX && bracket_index(page, 3, ')') != SIZE_MAX,
              "lone bracket: the wrapped pair was not swapped");
    }
    kpl_page_free(page);
}

static void test_right_to_left_brackets_far_apart_not_paired(void) {
    // Lone brackets on two lines far apart (other blocks) do not pair: both keep their codes.
    KPLPage *page = new_page();
    const uint32_t first[] = { 0x05D0, 0x05D1, ' ', ')', 0x05D2, 0x05D3 };
    const uint32_t second[] = { 0x05D6, 0x05D7, '(', ' ', 0x05D8, 0x05D9 };
    add_rtl_line(page, first, sizeof(first) / sizeof(first[0]), 100.0f);
    add_rtl_line(page, second, sizeof(second) / sizeof(second[0]), 400.0f);
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "far brackets: layout failed");
    CHECK(page->lineCount == 2, "far brackets: expected two lines");
    if (page->lineCount == 2) {
        CHECK(bracket_index(page, 0, ')') != SIZE_MAX && bracket_index(page, 1, '(') != SIZE_MAX,
              "far brackets: lines far apart were paired");
    }
    kpl_page_free(page);
}

static void check_bracket_run(float step, int chain) {
    // A page drawn mirrored, with a parenthesis that wraps: its first line holds an opener and then a whole pair in
    // square brackets ("(… [x] …"), the middle line holds none or, with chain set, a closer and a new opener
    // (")… (…"), and the last line closes. The whole run is swapped, at ordinary and at wide line spacing.
    KPLPage *page = new_page();
    const uint32_t opens[] = { 0x05D0, 0x05D1, ' ', ')', 0x05D2, ' ', ']', 0x05D3, '[', ' ', 0x05D4 };
    const uint32_t middle[] = { 0x05D5, 0x05D6, ' ', 0x05D7, 0x05D8 };
    const uint32_t middleChain[] = { 0x05D5, 0x05D6, '(', ' ', 0x05D7, ' ', ')', 0x05D8 };
    const uint32_t closes[] = { 0x05D9, 0x05DB, '(', ' ', 0x05DC, 0x05DE };
    add_rtl_line(page, opens, sizeof(opens) / sizeof(opens[0]), 100.0f);
    if (chain) {
        add_rtl_line(page, middleChain, sizeof(middleChain) / sizeof(middleChain[0]), 100.0f + step);
    } else {
        add_rtl_line(page, middle, sizeof(middle) / sizeof(middle[0]), 100.0f + step);
    }
    add_rtl_line(page, closes, sizeof(closes) / sizeof(closes[0]), 100.0f + 2.0f * step);
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "bracket run: layout failed");
    CHECK(page->lineCount == 3, "bracket run: expected three lines");
    if (page->lineCount == 3) {
        CHECK(bracket_index(page, 0, '(') != SIZE_MAX && bracket_index(page, 0, '[') < bracket_index(page, 0, ']'),
              "bracket run: the first line was not swapped");
        CHECK(bracket_index(page, 2, ')') != SIZE_MAX && bracket_index(page, 2, '(') == SIZE_MAX,
              "bracket run: the last line's closer was not swapped");
        if (chain) {
            CHECK(bracket_index(page, 1, ')') < bracket_index(page, 1, '('),
                  "bracket run: the chain line was not swapped");
        }
    }
    kpl_page_free(page);
}

static void test_right_to_left_bracket_run_uneven(void) {
    // The same opener and closer, but the closer sits after a step twice as wide as the one before it, as across the
    // space between two paragraphs. The run doesn't reach across that space, so the first line isn't paired with it.
    KPLPage *page = new_page();
    const uint32_t opens[] = { 0x05D0, 0x05D1, ' ', ')', 0x05D2, ' ', 0x05D4 };
    const uint32_t middle[] = { 0x05D5, 0x05D6, ' ', 0x05D7, 0x05D8 };
    const uint32_t closes[] = { 0x05D9, 0x05DB, '(', ' ', 0x05DC, 0x05DE };
    add_rtl_line(page, opens, sizeof(opens) / sizeof(opens[0]), 100.0f);
    add_rtl_line(page, middle, sizeof(middle) / sizeof(middle[0]), 114.0f);
    add_rtl_line(page, closes, sizeof(closes) / sizeof(closes[0]), 142.0f);
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "uneven bracket run: layout failed");
    CHECK(page->lineCount == 3, "uneven bracket run: expected three lines");
    if (page->lineCount == 3) {
        CHECK(bracket_index(page, 0, ')') != SIZE_MAX && bracket_index(page, 2, '(') != SIZE_MAX,
              "uneven bracket run: lines across a wider step were paired");
    }
    kpl_page_free(page);
}

static void test_right_to_left_bracket_runs(void) {
    check_bracket_run(14.0f, 0);
    check_bracket_run(14.0f, 1);
    check_bracket_run(36.0f, 0);  // three times the type size apart, as at 250% line spacing
    check_bracket_run(36.0f, 1);
}

static void test_right_to_left_prefix_hyphen_number(void) {
    // "ב-1990" as PDFium hands it back: the prefix letter, the digits, then the hyphen drawn between the two. The gap
    // from the prefix to the digits holds the hyphen, so no word space goes there.
    KPLPage *page = new_page();
    const uint32_t word[] = { 0x05D1, '1', '9', '9', '0', '-' };
    const float left[] = { 534.0f, 504.0f, 510.0f, 516.0f, 522.0f, 528.0f };
    for (size_t index = 0; index < 6; index++) {
        add_char(page, word[index], (KPLRect){ left[index], 89.4f, left[index] + 6.0f, 103.0f }, 100.0f, 12.0f, 0);
    }
    const uint32_t after[] = { 0x05D4, 0x05D9, 0x05D4 };
    for (size_t index = 0; index < 3; index++) {
        float x = 492.0f - 6.0f * (float)index;
        add_char(page, after[index], (KPLRect){ x - 6.0f, 89.4f, x, 103.0f }, 100.0f, 12.0f, 0);
    }
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "prefix hyphen: layout failed");
    CHECK(page->lineCount == 1, "prefix hyphen: expected one line");
    if (page->lineCount == 1 && page->lines[0].charCount > 1) {
        CHECK(page->chars[page->lines[0].firstChar].code == 0x05D1
                  && page->chars[page->lines[0].firstChar + 1].code == '1',
              "prefix hyphen: a space was put between the prefix letter and the digits");
    }
    kpl_page_free(page);
}

// MARK: - Memory running out, long spaced passages

// Defined when KudosPDFLayout.c and KudosPDFParagraphs.c are built with KPP_TESTING (see their Allocation sections):
// the count of allocations made in either file, the one to fail, and kpp_spaced_run_length's steps.
extern size_t kpp_test_allocations;
extern size_t kpp_test_fail_at;
extern size_t kpp_test_run_steps;

static size_t scene_break_count(const KPPDocument *document) {
    size_t count = 0;
    size_t markerLength = strlen(KPPSceneBreakMarker);
    for (size_t pageIndex = 0; pageIndex < document->pageCount; pageIndex++) {
        const KPPPage *page = &document->pages[pageIndex];
        for (size_t index = 0; index < page->count; index++) {
            const KPPBlock *block = &page->blocks[index];
            int same = block->length == markerLength;
            for (size_t at = 0; same && at < markerLength; at++) {
                same = block->text[at] == (uint16_t)(unsigned char)KPPSceneBreakMarker[at];
            }
            count += same ? 1u : 0u;
        }
    }
    return count;
}

typedef KPPDocument *(*OpenDocument)(const char *path, KPLError *error);

/// Opens `path` once to count the allocations the layout and paragraph code make for it, then once for each of them
/// with that one failing: every such run must give NULL with KPL_ERR_MEMORY, never a document with pages missing, cut
/// short, emptied or moved.
static void sweep_allocation_failures(const char *directory, const char *name, OpenDocument open, const char *mode) {
    char path[1024];
    snprintf(path, sizeof(path), "%s/%s.pdf", directory, name);
    kpp_test_fail_at = 0;
    kpp_test_allocations = 0;
    KPLError error = KPL_OK;
    KPPDocument *reference = open(path, &error);
    size_t total = kpp_test_allocations;
    CHECK(reference != NULL && total > 0, "%s %s: could not be read (error %d)", name, mode, (int)error);
    if (reference == NULL) {
        return;
    }
    size_t wrong = 0;
    size_t firstWrong = 0;
    for (size_t at = 1; at <= total; at++) {
        kpp_test_allocations = 0;
        kpp_test_fail_at = at;
        error = KPL_OK;
        KPPDocument *document = open(path, &error);
        if (document != NULL || error != KPL_ERR_MEMORY) {
            wrong++;
            firstWrong = firstWrong != 0 ? firstWrong : at;
        }
        kpp_document_free(document);
    }
    kpp_test_fail_at = 0;
    CHECK(wrong == 0, "%s %s: %zu of %zu failed allocations did not fail the document (first: allocation %zu)",
          name, mode, wrong, total, firstWrong);
    kpp_document_free(reference);
}

static void test_allocation_failures_fail_the_document(const char *directory) {
    // Between them these reach every allocation in both files that a PDF can: a side group merged into its page
    // (half_sideways), a turned page's lines put back in order (turned_page_order), drop caps joined to their lines
    // (drop_cap), glyphs put back into their gaps and characters above U+FFFF (astral_and_fallback_glyphs), vector
    // rules, fonts, and a page PDFium cannot read beside pages it can (bad_page).
    static const char *const names[] = {"line_joins", "drawn_rule_scene_break", "gap_scene_break",
                                        "indent_only_scene_break", "styled_runs", "bad_page",
                                        "unicode_hyphen_joins", "half_sideways", "turned_page_order", "drop_cap",
                                        "astral_and_fallback_glyphs"};
    for (size_t index = 0; index < sizeof(names) / sizeof(names[0]); index++) {
        sweep_allocation_failures(directory, names[index], kpp_styled_paragraphs, "paragraphs");
    }
    static const char *const lineNames[] = {"line_joins", "bad_page", "half_sideways"};
    for (size_t index = 0; index < sizeof(lineNames) / sizeof(lineNames[0]); index++) {
        sweep_allocation_failures(directory, lineNames[index], kpp_lines, "lines");
        sweep_allocation_failures(directory, lineNames[index], kpp_first_page_lines, "first page lines");
    }
}

/// A hand-built page of four prose lines, its characters added with allocation failures held off.
static KPLPage *prose_page_by_hand(void) {
    size_t failAt = kpp_test_fail_at;
    kpp_test_fail_at = 0;
    KPLPage *page = new_page();
    float baseline = 100.0f;
    for (int line = 0; line < 4; line++) {
        add_text(page, kProse[line], 72.0f, baseline, 12.0f, 0);
        baseline += 14.0f;
    }
    kpp_test_fail_at = failAt;
    return page;
}

static void test_layout_allocation_failures_fail_the_page(void) {
    // Each allocation kpl_build_layout makes counts with the paragraph code's (KPP_TESTING), and failing any one of
    // them fails the layout with KPL_ERR_MEMORY: none is passed over with a page laid out on less. (The sweeps over
    // PDFs below reach the allocations that pages built by hand do not, such as the body metrics', fonts' and the
    // line-pitch estimate's.)
    kpp_test_fail_at = 0;
    KPLPage *page = prose_page_by_hand();
    kpp_test_allocations = 0;
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK && page->blockCount == 1, "layout by hand: no block");
    size_t total = kpp_test_allocations;
    kpl_page_free(page);
    CHECK(total >= 5, "layout by hand: only %zu allocations counted", total);
    size_t wrong = 0;
    size_t firstWrong = 0;
    for (size_t at = 1; at <= total; at++) {
        page = prose_page_by_hand();
        kpp_test_allocations = 0;
        kpp_test_fail_at = at;
        KPLError error = kpl_build_layout(page, 0.0f);
        kpp_test_fail_at = 0;
        if (error != KPL_ERR_MEMORY) {
            wrong++;
            firstWrong = firstWrong != 0 ? firstWrong : at;
        }
        kpl_page_free(page);
    }
    CHECK(wrong == 0, "layout by hand: %zu of %zu failed allocations did not fail it (first: allocation %zu)", wrong,
          total, firstWrong);
}

static void test_page_out_of_memory_fails_the_builder(void) {
    // A page whose layout ran out of memory comes with no text: it fails the builder and kpp_page_lines, so it can
    // never stand in a document as an empty page (which the converter would OCR as if the page had no text layer).
    KPLPage *page = new_page();
    add_text(page, "the boats came in late", 72.0f, 100.0f, 12.0f, 0);
    CHECK(kpl_build_layout(page, 0.0f) == KPL_OK, "build failed");
    KPLPage failed;
    memset(&failed, 0, sizeof(failed));
    failed.pageBox = page->pageBox;
    failed.error = KPL_ERR_MEMORY;
    KPPBuilder *builder = kpp_builder_new();
    CHECK(kpp_builder_add_page(builder, page) == KPL_OK, "first page not added");
    CHECK(kpp_builder_add_page(builder, &failed) == KPL_ERR_MEMORY, "a page out of memory was added");
    CHECK(kpp_builder_add_page(builder, page) == KPL_ERR_MEMORY, "the builder took a page after one out of memory");
    KPPDocument *document = kpp_builder_finish(builder);
    CHECK(document == NULL, "a page out of memory left a document of %zu pages",
          document != NULL ? document->pageCount : 0);
    kpp_document_free(document);
    KPPPage lines;
    CHECK(kpp_page_lines(&failed, &lines) == KPL_ERR_MEMORY && lines.count == 0, "lines of a page out of memory");
    free(lines.blocks);  // left empty: nothing else to free
    // A page that could not be read for any other reason keeps its slot, empty, with its error.
    KPLPage unreadable;
    memset(&unreadable, 0, sizeof(unreadable));
    unreadable.pageBox = page->pageBox;
    unreadable.error = KPL_ERR_PAGE;
    builder = kpp_builder_new();
    CHECK(kpp_builder_add_page(builder, &unreadable) == KPL_OK && kpp_builder_add_page(builder, page) == KPL_OK,
          "unreadable page not added");
    document = kpp_builder_finish(builder);
    CHECK(document != NULL && document->pageCount == 2 && document->pages[0].count == 0
          && document->pages[0].error == KPL_ERR_PAGE && document->pages[1].count == 1,
          "unreadable page: slot not kept");
    kpp_document_free(document);
    kpl_page_free(page);
}

static void test_unreadable_page_keeps_its_slot(const char *directory) {
    // bad_page's second page points at contents that do not exist (PDFium reads it as a page with nothing on it): in
    // every entry point it is an empty page that says no memory ran out, and the pages after it stay in their slots.
    // (A page with a page error keeps its slot the same way: see test_page_out_of_memory_fails_the_builder.)
    char path[1024];
    snprintf(path, sizeof(path), "%s/bad_page.pdf", directory);
    OpenDocument opens[] = { kpp_styled_paragraphs, kpp_lines };
    for (size_t index = 0; index < 2; index++) {
        KPLError error = KPL_OK;
        KPPDocument *document = opens[index](path, &error);
        CHECK(document != NULL && document->pageCount == 4, "bad page %zu: no document of 4 pages", index);
        if (document != NULL && document->pageCount == 4) {
            CHECK(document->pages[1].count == 0 && document->pages[1].error != KPL_ERR_MEMORY,
                  "bad page %zu: page 2 is %zu blocks, error %d", index, document->pages[1].count,
                  (int)document->pages[1].error);
            CHECK(document->pages[0].count > 0 && document->pages[2].count > 0 && document->pages[3].count > 0,
                  "bad page %zu: pages lost", index);
        }
        kpp_document_free(document);
    }
}

static void test_page_loading_fails_on_memory(const char *directory) {
    // kpl_document_load_page gives NULL whenever memory runs out reading or laying out the page, or estimating the
    // document's line pitch first, never a page emptied with KPL_ERR_MEMORY. A pitch estimate that ran out is not
    // kept: the next call estimates again.
    char path[1024];
    snprintf(path, sizeof(path), "%s/line_joins.pdf", directory);
    kpp_test_fail_at = 0;
    KPLError error = KPL_OK;
    KPLDocument *document = kpl_document_open(path, &error);
    CHECK(document != NULL, "line_joins: not opened (error %d)", (int)error);
    if (document == NULL) {
        return;
    }
    kpp_test_allocations = 0;
    float pitch = kpl_document_line_pitch(document);
    size_t pitchAllocations = kpp_test_allocations;
    KPLPage *page = kpl_document_load_page(document, 0);
    size_t pageAllocations = kpp_test_allocations - pitchAllocations;
    CHECK(pitch > 0.0f && page != NULL && page->error == KPL_OK && page->blockCount > 0, "line_joins: page 1 empty");
    kpl_page_free(page);
    kpl_document_close(document);
    size_t wrong = 0;
    for (size_t at = 1; at <= pitchAllocations + pageAllocations; at++) {
        document = kpl_document_open(path, &error);
        if (document == NULL) {
            wrong++;
            continue;
        }
        kpp_test_allocations = 0;
        kpp_test_fail_at = at;
        page = kpl_document_load_page(document, 0);
        kpp_test_fail_at = 0;
        if (page != NULL) {
            wrong++;
        }
        kpl_page_free(page);
        if (at <= pitchAllocations) {
            // The estimate failed: it is made again, whole, for the next page.
            page = kpl_document_load_page(document, 0);
            if (page == NULL || page->blockCount == 0 || kpl_document_line_pitch(document) != pitch) {
                wrong++;
            }
            kpl_page_free(page);
        }
        kpl_document_close(document);
    }
    CHECK(wrong == 0, "page loading: %zu wrong of %zu failed allocations", wrong, pitchAllocations + pageAllocations);
}

/// One paragraph of `lines` lines of prose at 10 pt, its first line indented, from `baseline` down. Returns the
/// baseline after it.
static float add_paragraph(KPLPage *page, size_t lines, float baseline, size_t seed) {
    for (size_t line = 0; line < lines; line++) {
        const char *text = kProse[(seed + line) % 4];
        char piece[128];
        size_t length = strlen(text);
        if (line == 0) {
            length -= 5;                   // the indent's width
        } else if (line + 1 == lines) {
            length = length * 2 / 3;       // a paragraph's short last line
        }
        memcpy(piece, text, length);
        piece[length] = '\0';
        add_text(page, piece, line == 0 ? 97.0f : 72.0f, baseline, 10.0f, 0);
        baseline += 12.0f;
    }
    return baseline;
}

/// A page of `count` three-line paragraphs set one under another with 10 pt between each two (`spaced`: wider than
/// three quarters of a line, narrower than a full line step, as a passage set with space after its paragraphs) or
/// with no space between them at all (the first-line indent alone marks them).
/// Built with allocation failures held off and the count left as it was, so a sweep over a book of such pages fails
/// the paragraph code's allocations alone.
static KPLPage *indented_page(size_t count, int spaced) {
    size_t allocations = kpp_test_allocations;
    size_t failAt = kpp_test_fail_at;
    kpp_test_fail_at = 0;
    KPLPage *page = new_page();
    float baseline = 80.0f;
    for (size_t index = 0; index < count; index++) {
        baseline = add_paragraph(page, 3, baseline, index) + (spaced ? 10.0f : 0.0f);
    }
    if (kpl_build_layout(page, 0.0f) != KPL_OK) {
        abort();
    }
    kpp_test_allocations = allocations;
    kpp_test_fail_at = failAt;
    return page;
}

/// A book whose paragraphs follow one another with no space between them (12 such pages), then `spacedPages` pages
/// each holding three paragraphs with space between them (indented_page). Returns NULL when memory ran out.
static KPPDocument *spaced_passage_book(size_t spacedPages, size_t *addFailures) {
    KPPBuilder *builder = kpp_builder_new();
    for (size_t index = 0; index < 12 + spacedPages; index++) {
        KPLPage *page = indented_page(index < 12 ? 13 : 3, index >= 12);
        if (kpp_builder_add_page(builder, page) != KPL_OK && addFailures != NULL) {
            (*addFailures)++;
        }
        kpl_page_free(page);
    }
    return kpp_builder_finish(builder);
}

static void test_long_spaced_passage_stays_linear(void) {
    // A passage set with space between its paragraphs, running across many short pages, in a book whose
    // paragraphs otherwise have no space between them: no boundary in it is a scene break, and telling so costs each
    // boundary a few steps, not a walk over the whole passage.
    kpp_test_run_steps = 0;
    // (60 pages: 120 spaced boundaries against the 144 with no space before, so the book still reads as one whose
    // paragraphs have no space between them.)
    KPPDocument *document = spaced_passage_book(60, NULL);
    CHECK(document != NULL && document->pageCount == 72, "spaced passage: no document");
    if (document != NULL) {
        CHECK(scene_break_count(document) == 0, "spaced passage: %zu scene breaks inside a spaced passage",
              scene_break_count(document));
        CHECK(kpp_test_run_steps > 0 && kpp_test_run_steps <= 4 * 120, "spaced passage: %zu steps for 120 boundaries",
              kpp_test_run_steps);
    }
    kpp_document_free(document);
    // Two such boundaries in a row are the breaks around a scene of one paragraph: both stay.
    document = spaced_passage_book(1, NULL);
    CHECK(document != NULL && scene_break_count(document) == 2,
          "spaced passage: two boundaries in a row gave %zu breaks",
          document != NULL ? scene_break_count(document) : 0);
    kpp_document_free(document);
}

static void test_builder_failure_is_sticky(void) {
    // A caller that ignores a failed add (as the entry points once did) still gets NULL from kpp_builder_finish, never
    // a book with a page cut short or later pages in the wrong slots; nothing leaks either way.
    kpp_test_fail_at = 0;
    kpp_test_allocations = 0;
    KPPDocument *reference = spaced_passage_book(3, NULL);
    size_t total = kpp_test_allocations;
    size_t wrong = 0;
    for (size_t at = 1; reference != NULL && at <= total; at++) {
        kpp_test_allocations = 0;
        kpp_test_fail_at = at;
        size_t addFailures = 0;
        KPPDocument *document = spaced_passage_book(3, &addFailures);
        kpp_test_fail_at = 0;
        if (document != NULL) {
            wrong++;
        }
        kpp_document_free(document);
    }
    kpp_test_fail_at = 0;
    CHECK(reference != NULL && total > 0 && wrong == 0, "builder: %zu of %zu failed allocations gave a document", wrong,
          total);
    kpp_document_free(reference);
}

int main(int argc, char **argv) {
    test_bad_box_keeps_line_and_measure();
    test_zero_size_boxes_count();
    test_close_baselines_not_glued();
    test_superscript_stays_in_line();
    test_generated_space_is_a_hint();
    test_paragraph_boundaries_from_baselines();
    test_empty_page();
    test_utf16_ranges_and_page_numbers();
    test_gaps_measured_between_advances();
    test_cjk_takes_no_spaces();
    test_right_to_left_lines();
    test_letter_spaced_words();
    test_many_put_back_glyphs_stay_fast();
    test_column_gutter_needs_evidence_and_no_space_glyph();
    test_running_heads_split();
    test_edge_body_lines_stay_whole();
    test_row_major_columns_split();
    test_crowded_baseline_stays_fast();
    test_internal_marks_never_reach_callers();
    test_leading_spaces_stay_fast();
    test_right_to_left_brackets_mirror();
    test_right_to_left_brackets_as_meant_stay();
    test_right_to_left_brackets_across_lines();
    test_right_to_left_lone_bracket_not_paired_across_lines();
    test_right_to_left_brackets_far_apart_not_paired();
    test_right_to_left_bracket_runs();
    test_right_to_left_bracket_run_uneven();
    test_right_to_left_prefix_hyphen_number();
    test_long_spaced_passage_stays_linear();
    test_builder_failure_is_sticky();
    test_layout_allocation_failures_fail_the_page();
    test_page_out_of_memory_fails_the_builder();
    if (argc > 1) {
        // The directory make_test_pdfs.py wrote.
        test_unreadable_page_keeps_its_slot(argv[1]);
        test_page_loading_fails_on_memory(argv[1]);
        test_allocation_failures_fail_the_document(argv[1]);
    }
    printf("%d checks, %d failures\n", checks, failures);
    return failures == 0 ? 0 : 1;
}
