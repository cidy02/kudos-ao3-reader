// Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.
//
// kpl_dump: prints what KudosPDFLayout and KudosPDFParagraphs make of a PDF, as JSON, for the Python harness.
//   kpl_dump paragraphs FILE.pdf   styled paragraphs per page (what the converter imports)
//   kpl_dump lines FILE.pdf        lines per page
//   kpl_dump layout FILE.pdf       lines and blocks with their boxes (for debugging)

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "KudosPDFLayout.h"
#include "KudosPDFParagraphs.h"

static void put_code(FILE *out, uint32_t code) {
    if (code == '"' || code == '\\') {
        fprintf(out, "\\%c", (char)code);
    } else if (code == '\n') {
        fputs("\\n", out);
    } else if (code == '\r') {
        fputs("\\r", out);
    } else if (code == '\t') {
        fputs("\\t", out);
    } else if (code < 0x20) {
        fprintf(out, "\\u%04x", (unsigned)code);
    } else if (code < 0x80) {
        fputc((int)code, out);
    } else if (code < 0x800) {
        fputc((int)(0xC0 | (code >> 6)), out);
        fputc((int)(0x80 | (code & 0x3F)), out);
    } else if (code < 0x10000) {
        fputc((int)(0xE0 | (code >> 12)), out);
        fputc((int)(0x80 | ((code >> 6) & 0x3F)), out);
        fputc((int)(0x80 | (code & 0x3F)), out);
    } else {
        fputc((int)(0xF0 | (code >> 18)), out);
        fputc((int)(0x80 | ((code >> 12) & 0x3F)), out);
        fputc((int)(0x80 | ((code >> 6) & 0x3F)), out);
        fputc((int)(0x80 | (code & 0x3F)), out);
    }
}

/// Writes UTF-16 units [start, end) as a JSON string.
static void put_utf16(FILE *out, const uint16_t *units, size_t start, size_t end) {
    fputc('"', out);
    for (size_t index = start; index < end; index++) {
        uint32_t code = units[index];
        if (code >= 0xD800 && code <= 0xDBFF && index + 1 < end && units[index + 1] >= 0xDC00
            && units[index + 1] <= 0xDFFF) {
            code = 0x10000 + ((code - 0xD800) << 10) + (uint32_t)(units[index + 1] - 0xDC00);
            index++;
        }
        put_code(out, code);
    }
    fputc('"', out);
}

static void put_ranges(FILE *out, const char *name, const KPPBlock *block, const KPPRange *ranges, size_t count) {
    fprintf(out, ", \"%s\": [", name);
    for (size_t index = 0; index < count; index++) {
        fputs(index ? ", " : "", out);
        put_utf16(out, block->text, ranges[index].location, ranges[index].location + ranges[index].length);
    }
    fputc(']', out);
}

static int dump_document(const KPPDocument *document, int styled) {
    printf("{\"pages\": [\n");
    for (size_t pageIndex = 0; pageIndex < document->pageCount; pageIndex++) {
        const KPPPage *page = &document->pages[pageIndex];
        printf("  {\"error\": %d, \"blocks\": [\n", (int)page->error);
        for (size_t index = 0; index < page->count; index++) {
            const KPPBlock *block = &page->blocks[index];
            printf("    {\"text\": ");
            put_utf16(stdout, block->text, 0, block->length);
            if (styled) {
                put_ranges(stdout, "italic", block, block->italic, block->italicCount);
                put_ranges(stdout, "bold", block, block->bold, block->boldCount);
                printf(", \"centered\": %s, \"larger\": %s", block->isCentered ? "true" : "false",
                       block->isLargerThanBody ? "true" : "false");
            }
            printf("}%s\n", index + 1 < page->count ? "," : "");
        }
        printf("  ]}%s\n", pageIndex + 1 < document->pageCount ? "," : "");
    }
    printf("]}\n");
    return 0;
}

static void put_rect(KPLRect r) {
    printf("[%.2f, %.2f, %.2f, %.2f]", (double)r.x0, (double)r.y0, (double)r.x1, (double)r.y1);
}

static int dump_layout(const char *path) {
    KPLError error = KPL_OK;
    KPLDocument *document = kpl_document_open(path, &error);
    if (document == NULL) {
        printf("{\"error\": %d}\n", (int)error);
        return 0;
    }
    size_t pageCount = kpl_document_page_count(document);
    printf("{\"pages\": [\n");
    for (size_t pageIndex = 0; pageIndex < pageCount; pageIndex++) {
        KPLPage *page = kpl_document_load_page(document, pageIndex);
        if (page == NULL) {
            // Memory ran out: no page to show, and the pages after it would stand in the wrong places.
            fprintf(stderr, "page %zu: out of memory\n", pageIndex + 1);
            kpl_document_close(document);
            return 1;
        }
        printf("  {\"error\": %d, \"pageBox\": ", (int)page->error);
        put_rect(page->pageBox);
        printf(", \"blocks\": [\n");
        for (size_t blockIndex = 0; blockIndex < page->blockCount; blockIndex++) {
            const KPLBlock *block = &page->blocks[blockIndex];
            printf("    {\"box\": ");
            put_rect(block->box);
            printf(", \"lines\": [\n");
            for (size_t lineIndex = 0; lineIndex < block->lineCount; lineIndex++) {
                const KPLLine *line = &page->lines[block->firstLine + lineIndex];
                printf("      {\"baseline\": %.2f, \"size\": %.2f, \"maxSize\": %.2f, \"rtl\": %s, \"box\": ",
                       (double)line->baseline, (double)line->size, (double)line->maxSize, line->rtl ? "true" : "false");
                put_rect(line->box);
                printf(", \"text\": \"");
                for (size_t c = 0; c < line->charCount; c++) {
                    put_code(stdout, page->chars[line->firstChar + c].code);
                }
                printf("\"}%s\n", lineIndex + 1 < block->lineCount ? "," : "");
            }
            printf("    ]}%s\n", blockIndex + 1 < page->blockCount ? "," : "");
        }
        printf("  ], \"vectors\": [");
        for (size_t v = 0; v < page->vectorCount; v++) {
            printf("%s{\"rect\": %s, \"box\": ", v ? ", " : "", page->vectors[v].isRectangle ? "true" : "false");
            put_rect(page->vectors[v].box);
            printf("}");
        }
        printf("]}%s\n", pageIndex + 1 < pageCount ? "," : "");
        kpl_page_free(page);
    }
    printf("]}\n");
    kpl_document_close(document);
    return 0;
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "usage: %s paragraphs|lines|firstlines|layout FILE.pdf\n", argv[0]);
        return 2;
    }
    const char *mode = argv[1];
    const char *path = argv[2];
    if (strcmp(mode, "layout") == 0) {
        return dump_layout(path);
    }
    int styled = strcmp(mode, "paragraphs") == 0;
    int first = strcmp(mode, "firstlines") == 0;
    if (!styled && !first && strcmp(mode, "lines") != 0) {
        fprintf(stderr, "unknown mode %s\n", mode);
        return 2;
    }
    KPLError error = KPL_OK;
    KPPDocument *document = styled ? kpp_styled_paragraphs(path, &error)
                            : first ? kpp_first_page_lines(path, &error) : kpp_lines(path, &error);
    if (document == NULL) {
        printf("{\"error\": %d}\n", (int)error);
        return 0;
    }
    dump_document(document, styled);
    kpp_document_free(document);
    return 0;
}
