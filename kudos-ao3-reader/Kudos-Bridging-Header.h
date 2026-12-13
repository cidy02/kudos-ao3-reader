// Objective-C surface visible to Swift.
//
// Only the PDF text shim lives here. Kudos is otherwise pure Swift; the shim is Objective-C over portable C
// (KudosPDFLayout.c, KudosPDFParagraphs.c) because the app target is a file-system-synchronized folder: `.m` and
// `.c` files are picked up automatically, so this one build setting replaces a modulemap-based C target.
#import "KudosPDFText.h"
