// Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.

#import "KudosPDFText.h"

#import "KudosPDFParagraphs.h"

NSErrorDomain const KudosPDFTextErrorDomain = @"KudosPDFTextErrorDomain";
NSInteger const KudosPDFTextErrorOutOfMemory = KPL_ERR_MEMORY;

@implementation KudosPDFBlock

- (instancetype)initWithText:(NSString *)text
                italicRanges:(NSArray<NSValue *> *)italicRanges
                  boldRanges:(NSArray<NSValue *> *)boldRanges
                  isCentered:(BOOL)isCentered
            isLargerThanBody:(BOOL)isLargerThanBody {
    self = [super init];
    if (self != nil) {
        _text = [text copy];
        _italicRanges = [italicRanges copy];
        _boldRanges = [boldRanges copy];
        _isCentered = isCentered;
        _isLargerThanBody = isLargerThanBody;
    }
    return self;
}

- (instancetype)initWithText:(NSString *)text
                italicRanges:(NSArray<NSValue *> *)italicRanges
                  boldRanges:(NSArray<NSValue *> *)boldRanges {
    return [self initWithText:text italicRanges:italicRanges boldRanges:boldRanges isCentered:NO isLargerThanBody:NO];
}

@end

static NSString *KudosStringFromBlock(const KPPBlock *block) {
    if (block->length == 0) {
        return @"";
    }
    return [[NSString alloc] initWithCharacters:(const unichar *)block->text length:block->length];
}

static NSArray<NSValue *> *KudosRanges(const KPPRange *ranges, size_t count) {
    NSMutableArray<NSValue *> *values = [NSMutableArray arrayWithCapacity:count];
    for (size_t index = 0; index < count; index++) {
        [values addObject:[NSValue valueWithRange:NSMakeRange((NSUInteger)ranges[index].location,
                                                              (NSUInteger)ranges[index].length)]];
    }
    return values;
}

/// Runs `open` on the file and hands back the C document, or NULL when the path is empty or unreadable, with why in
/// `outError`: KPL_ERR_MEMORY when memory ran out while any page was read or laid out. The C code then gives no
/// document at all; a page that still says it ran out fails the document here too, so no caller is ever handed a
/// document with such a page standing empty.
static KPPDocument *KudosOpen(NSString *path, KPPDocument *(*open)(const char *, KPLError *), KPLError *outError) {
    *outError = KPL_ERR_FILE;
    if (path.length == 0) {
        return NULL;
    }
    const char *fileSystemPath = path.fileSystemRepresentation;
    if (fileSystemPath == NULL) {
        return NULL;
    }
    KPLError error = KPL_OK;
    KPPDocument *document = open(fileSystemPath, &error);
    for (size_t pageIndex = 0; document != NULL && pageIndex < document->pageCount; pageIndex++) {
        if (document->pages[pageIndex].error == KPL_ERR_MEMORY) {
            kpp_document_free(document);
            document = NULL;
            error = KPL_ERR_MEMORY;
        }
    }
    if (document == NULL) {
        *outError = error != KPL_OK ? error : KPL_ERR_UNKNOWN;
        NSLog(@"KudosPDFText: could not read PDF (error %d)", (int)*outError);
    } else {
        *outError = KPL_OK;
    }
    return document;
}

@implementation KudosPDFText

+ (nullable NSArray<NSArray<NSString *> *> *)paragraphsPerPageForPDFAtPath:(NSString *)path {
    NSArray<NSArray<KudosPDFBlock *> *> *styled = [self styledParagraphsPerPageForPDFAtPath:path];
    if (styled == nil) {
        return nil;
    }
    NSMutableArray<NSArray<NSString *> *> *pages = [NSMutableArray arrayWithCapacity:styled.count];
    for (NSArray<KudosPDFBlock *> *blocks in styled) {
        NSMutableArray<NSString *> *texts = [NSMutableArray arrayWithCapacity:blocks.count];
        for (KudosPDFBlock *block in blocks) {
            [texts addObject:block.text];
        }
        [pages addObject:texts];
    }
    return pages;
}

+ (nullable NSArray<NSArray<KudosPDFBlock *> *> *)styledParagraphsPerPageForPDFAtPath:(NSString *)path {
    return [self styledParagraphsPerPageForPDFAtPath:path error:NULL];
}

+ (nullable NSArray<NSArray<KudosPDFBlock *> *> *)styledParagraphsPerPageForPDFAtPath:(NSString *)path
                                                                                error:(NSError **)error {
    KPLError code = KPL_OK;
    KPPDocument *document = KudosOpen(path, kpp_styled_paragraphs, &code);
    if (document == NULL) {
        if (error != NULL) {
            NSString *reason = code == KPL_ERR_MEMORY ? @"Kudos ran out of memory while reading this PDF."
                                                      : @"Kudos could not open this PDF.";
            *error = [NSError errorWithDomain:KudosPDFTextErrorDomain
                                         code:(NSInteger)code
                                     userInfo:@{NSLocalizedDescriptionKey: reason}];
        }
        return nil;
    }
    NSMutableArray<NSArray<KudosPDFBlock *> *> *pages = [NSMutableArray arrayWithCapacity:document->pageCount];
    for (size_t pageIndex = 0; pageIndex < document->pageCount; pageIndex++) {
        @autoreleasepool {
            const KPPPage *page = &document->pages[pageIndex];
            if (page->error != KPL_OK) {
                NSLog(@"KudosPDFText: page %zu could not be read (error %d)", pageIndex + 1, (int)page->error);
            }
            NSMutableArray<KudosPDFBlock *> *blocks = [NSMutableArray arrayWithCapacity:page->count];
            for (size_t index = 0; index < page->count; index++) {
                const KPPBlock *block = &page->blocks[index];
                [blocks addObject:[[KudosPDFBlock alloc] initWithText:KudosStringFromBlock(block)
                                                         italicRanges:KudosRanges(block->italic, block->italicCount)
                                                           boldRanges:KudosRanges(block->bold, block->boldCount)
                                                           isCentered:block->isCentered != 0
                                                     isLargerThanBody:block->isLargerThanBody != 0]];
            }
            [pages addObject:blocks];
        }
    }
    kpp_document_free(document);
    return pages;
}

+ (nullable NSArray<NSArray<NSString *> *> *)linesPerPageForPDFAtPath:(NSString *)path {
    KPLError code = KPL_OK;
    KPPDocument *document = KudosOpen(path, kpp_lines, &code);
    if (document == NULL) {
        return nil;
    }
    NSMutableArray<NSArray<NSString *> *> *pages = [NSMutableArray arrayWithCapacity:document->pageCount];
    for (size_t pageIndex = 0; pageIndex < document->pageCount; pageIndex++) {
        const KPPPage *page = &document->pages[pageIndex];
        NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithCapacity:page->count];
        for (size_t index = 0; index < page->count; index++) {
            [lines addObject:KudosStringFromBlock(&page->blocks[index])];
        }
        [pages addObject:lines];
    }
    kpp_document_free(document);
    return pages;
}

+ (nullable NSArray<NSString *> *)linesOfFirstPageForPDFAtPath:(NSString *)path {
    KPLError code = KPL_OK;
    KPPDocument *document = KudosOpen(path, kpp_first_page_lines, &code);
    if (document == NULL) {
        return nil;
    }
    NSMutableArray<NSString *> *lines = nil;
    if (document->pageCount > 0) {
        const KPPPage *page = &document->pages[0];
        lines = [NSMutableArray arrayWithCapacity:page->count];
        for (size_t index = 0; index < page->count; index++) {
            [lines addObject:KudosStringFromBlock(&page->blocks[index])];
        }
    }
    kpp_document_free(document);
    return lines;
}

@end
