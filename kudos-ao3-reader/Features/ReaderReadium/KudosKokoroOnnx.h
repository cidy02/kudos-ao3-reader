// Plain-C surface over ONNX Runtime's C API for the Kokoro v1.0 ONNX model.
//
// Swift sees only these functions (through Kudos-Bridging-Header.h), never an
// ONNX Runtime type, so the header compiles on every platform the app target
// builds for. ONNX Runtime itself is linked on iOS only (the package product
// is `platformFilter = ios`); elsewhere `KudosKokoroOnnxIsAvailable()` is 0
// and `KudosKokoroOnnxCreate` returns NULL.
//
// Threading: a handle must not be used from two threads at once. Kudos runs
// it only on one serial dispatch queue and destroys it when the last Swift
// reference goes away, after every run has returned.

#ifndef KUDOS_KOKORO_ONNX_H
#define KUDOS_KOKORO_ONNX_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct KudosKokoroOnnx KudosKokoroOnnx;

/// 1 when ONNX Runtime is linked into this build, else 0.
int KudosKokoroOnnxIsAvailable(void);

/// Loads `modelPath` into a new ONNX Runtime session.
///
/// `useCoreML` != 0 asks for ONNX Runtime's Core ML execution provider
/// (unsupported graph parts still run on the CPU). Returns NULL on failure and
/// writes a NUL-terminated message into `error` (when non-NULL).
KudosKokoroOnnx *KudosKokoroOnnxCreate(
    const char *modelPath,
    int numThreads,
    int useCoreML,
    char *error,
    size_t errorCapacity
);

/// Synthesises one utterance.
///
/// `tokens` are the padded Kokoro ids (`[0, ids..., 0]`), `style` the 256
/// floats of the voice row, `speed` 1.0 for normal. On success returns 0 and
/// sets `*outSamples` to a malloc'd buffer of `*outCount` 24 kHz mono floats,
/// which the caller frees with `KudosKokoroOnnxFreeSamples`. On failure
/// returns non-zero, leaves `*outSamples` NULL and writes `error`.
int KudosKokoroOnnxRun(
    KudosKokoroOnnx *handle,
    const int64_t *tokens,
    size_t tokenCount,
    const float *style,
    size_t styleCount,
    float speed,
    float **outSamples,
    size_t *outCount,
    char *error,
    size_t errorCapacity
);

void KudosKokoroOnnxFreeSamples(float *samples);

/// Releases the session. NULL is ignored.
void KudosKokoroOnnxDestroy(KudosKokoroOnnx *handle);

#ifdef __cplusplus
}
#endif

#endif
