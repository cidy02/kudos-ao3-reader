// Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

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
/// Returns nil when the document cannot be opened, so the caller can fall back.
+ (nullable NSArray<NSArray<NSString *> *> *)paragraphsPerPageForPDFAtPath:(NSString *)path
    NS_SWIFT_NAME(paragraphsPerPage(forPDFAtPath:));

/// One entry per page, each holding that page's paragraph blocks with UTF-16 italic and bold runs.
///
/// Same blocks and rules as `paragraphsPerPage(forPDFAtPath:)`; scene-break `* * *` blocks carry no styling.
/// Returns nil when the document cannot be opened, so the caller can fall back.
+ (nullable NSArray<NSArray<KudosPDFBlock *> *> *)styledParagraphsPerPageForPDFAtPath:(NSString *)path
    NS_SWIFT_NAME(styledParagraphsPerPage(forPDFAtPath:));

/// One entry per page, each holding that page's lines, not paragraphs (for metadata pages whose `Label: value`
/// rows must be read one line at a time).
/// Returns nil when the document cannot be opened.
+ (nullable NSArray<NSArray<NSString *> *> *)linesPerPageForPDFAtPath:(NSString *)path
    NS_SWIFT_NAME(linesPerPage(forPDFAtPath:));

@end

NS_ASSUME_NONNULL_END
