// Objective-C surface visible to Swift.
//
// The PDF text shim and the Kokoro ONNX Runtime shim live here. Kudos is otherwise pure Swift; the PDF shim is Objective-C over portable C
// (KudosPDFLayout.c, KudosPDFParagraphs.c) because the app target is a file-system-synchronized folder: `.m` and
// `.c` files are picked up automatically, so this one build setting replaces a modulemap-based C target.
// KudosKokoroOnnx.h is plain C over ONNX Runtime's C API (KudosKokoroOnnx.c); it names no ONNX Runtime type.
#import "KudosPDFText.h"
#import "KudosKokoroOnnx.h"
