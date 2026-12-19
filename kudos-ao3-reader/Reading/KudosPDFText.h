// Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The domain of the errors `readStyledParagraphsPerPage(forPDFAtPath:)` throws. Codes are KudosPDFLayout's KPLError
/// values (1 file unreadable, 2 not a PDF, 3 needs a password, 4 unsupported encryption, 6 out of memory, ...).
FOUNDATION_EXPORT NSErrorDomain const KudosPDFTextErrorDomain;
/// The code of the error thrown when memory ran out while any of the document's pages was read, laid out or turned
/// into paragraphs: the import must fail, as falling back would make a book with pages missing.
FOUNDATION_EXPORT NSInteger const KudosPDFTextErrorOutOfMemory;

/// One extracted paragraph block together with its inline italic and bold runs.
///
/// Ranges are UTF-16 `NSRange` values wrapped in `NSValue`, indexing into `text`.
@interface KudosPDFBlock : NSObject

@property (nonatomic, copy, readonly) NSString *text;
@property (nonatomic, copy, readonly) NSArray<NSValue *> *italicRanges;
@property (nonatomic, copy, readonly) NSArray<NSValue *> *boldRanges;
/// A single-line block centered on the page (headings, scene-break glyphs).
@property (nonatomic, readonly) BOOL isCentered;
/// A single-line block set clearly taller than the document's body text (display headings).
@property (nonatomic, readonly) BOOL isLargerThanBody;

- (instancetype)initWithText:(NSString *)text
                italicRanges:(NSArray<NSValue *> *)italicRanges
                  boldRanges:(NSArray<NSValue *> *)boldRanges
                  isCentered:(BOOL)isCentered
            isLargerThanBody:(BOOL)isLargerThanBody NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithText:(NSString *)text
                italicRanges:(NSArray<NSValue *> *)italicRanges
                  boldRanges:(NSArray<NSValue *> *)boldRanges;
- (instancetype)init NS_UNAVAILABLE;

@end

/// PDF text for the importer: PDFium reads characters and positions, and Kudos's own portable C code
/// (KudosPDFLayout.c, KudosPDFParagraphs.c) groups them into lines and paragraphs. This class only converts that
/// C output to Foundation types, so the same rules run unchanged on Android.
@interface KudosPDFText : NSObject

/// One entry per page, each holding that page's paragraphs in reading order: wrapped prose lines joined with a
/// single space, deliberate short lines (verse, lyrics) kept as `\n`.
/// Returns nil when the document cannot be opened, so the caller can fall back, and when memory runs out while its
/// pages are laid out (never some pages, or a page emptied).
+ (nullable NSArray<NSArray<NSString *> *> *)paragraphsPerPageForPDFAtPath:(NSString *)path
    NS_SWIFT_NAME(paragraphsPerPage(forPDFAtPath:));

/// One entry per page, each holding that page's paragraph blocks with UTF-16 italic and bold runs.
///
/// Same blocks and rules as `paragraphsPerPage(forPDFAtPath:)`; scene-break `* * *` blocks carry no styling.
/// Returns nil as `paragraphsPerPage(forPDFAtPath:)` does; use `readStyledParagraphsPerPage(forPDFAtPath:)` to tell
/// the two apart.
+ (nullable NSArray<NSArray<KudosPDFBlock *> *> *)styledParagraphsPerPageForPDFAtPath:(NSString *)path
    NS_SWIFT_NAME(styledParagraphsPerPage(forPDFAtPath:));

/// The same blocks as `styledParagraphsPerPage(forPDFAtPath:)`, throwing an error in `KudosPDFTextErrorDomain`
/// instead of returning nil, so the caller can tell a document that cannot be opened (fall back) from one whose
/// layout ran out of memory on any page (`KudosPDFTextErrorOutOfMemory`: fail). It never returns a document with a
/// page that ran out standing empty.
+ (nullable NSArray<NSArray<KudosPDFBlock *> *> *)styledParagraphsPerPageForPDFAtPath:(NSString *)path
                                                                                error:(NSError **)error
    NS_SWIFT_NAME(readStyledParagraphsPerPage(forPDFAtPath:));

/// One entry per page, each holding that page's lines, not paragraphs (for metadata pages whose `Label: value`
/// rows must be read one line at a time).
/// Returns nil when the document cannot be opened, and when memory runs out while any page is laid out (never some
/// pages, or a page emptied).
+ (nullable NSArray<NSArray<NSString *> *> *)linesPerPageForPDFAtPath:(NSString *)path
    NS_SWIFT_NAME(linesPerPage(forPDFAtPath:));

/// The first page's lines, as `linesPerPage(forPDFAtPath:)?.first` gives them, without reading the pages after it.
/// Returns nil when the document cannot be opened or has no pages, and when memory runs out while the page (or the
/// line-pitch estimate its layout uses) is laid out (never an empty or partial page).
+ (nullable NSArray<NSString *> *)linesOfFirstPageForPDFAtPath:(NSString *)path
    NS_SWIFT_NAME(linesOfFirstPage(forPDFAtPath:));

@end

NS_ASSUME_NONNULL_END
