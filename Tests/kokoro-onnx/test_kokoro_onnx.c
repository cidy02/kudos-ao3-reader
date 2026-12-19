// Kudos original code. Tests KudosKokoroOnnx.c against ONNX Runtime's C API on Linux, with the small models
// gen_models.py writes. Run through run.sh.
#include "KudosKokoroOnnx.h"

#include <stdio.h>
#include <string.h>

static int failures = 0;

#define CHECK(condition, ...)                       \
    do {                                            \
        if (!(condition)) {                         \
            failures++;                             \
            fprintf(stderr, "FAIL: " __VA_ARGS__);  \
            fprintf(stderr, "\n");                  \
        }                                           \
    } while (0)

static KudosKokoroOnnx *load(const char *dir, const char *name, char *error, size_t capacity) {
    char path[1024];
    snprintf(path, sizeof path, "%s/%s", dir, name);
    return KudosKokoroOnnxCreate(path, 1, 0, error, capacity);
}

int main(int argc, char **argv) {
    if (argc != 2) {
        fprintf(stderr, "usage: test_kokoro_onnx MODELDIR\n");
        return 2;
    }
    const char *dir = argv[1];
    char error[512];
    float style[256];
    for (int index = 0; index < 256; index++) style[index] = 0.0f;
    const int64_t tokens[4] = {0, 10, 20, 0};

    // A float32 audio output loads and runs: samples are tokens times speed.
    error[0] = 0;
    KudosKokoroOnnx *good = load(dir, "good.onnx", error, sizeof error);
    CHECK(good != NULL, "good.onnx did not load: %s", error);
    if (good) {
        float *samples = NULL;
        size_t count = 0;
        int failed = KudosKokoroOnnxRun(good, tokens, 4, style, 256, 2.0f, &samples, &count, error, sizeof error);
        CHECK(failed == 0, "good.onnx run failed: %s", error);
        CHECK(count == 4, "good.onnx gave %zu samples, not 4", count);
        if (samples && count == 4) {
            CHECK(samples[1] == 20.0f && samples[2] == 40.0f, "good.onnx samples %g %g", samples[1], samples[2]);
        }
        KudosKokoroOnnxFreeSamples(samples);
        KudosKokoroOnnxDestroy(good);
    }

    // An output that is not float32 is refused when the model loads, before any run could copy it as floats.
    static const char *const wrong[] = {"half.onnx", "int16.onnx"};
    for (size_t index = 0; index < sizeof wrong / sizeof wrong[0]; index++) {
        error[0] = 0;
        KudosKokoroOnnx *handle = load(dir, wrong[index], error, sizeof error);
        CHECK(handle == NULL, "%s loaded although its audio output is not float32", wrong[index]);
        CHECK(handle != NULL || strstr(error, "not float32") != NULL, "%s gave the error \"%s\"", wrong[index],
              error);
        if (handle) {
            float *samples = NULL;
            size_t count = 0;
            int failed = KudosKokoroOnnxRun(handle, tokens, 4, style, 256, 1.0f, &samples, &count, error,
                                            sizeof error);
            CHECK(failed != 0, "%s ran and gave %zu samples", wrong[index], count);
            KudosKokoroOnnxFreeSamples(samples);
            KudosKokoroOnnxDestroy(handle);
        }
    }

    printf("kokoro-onnx: %d failures\n", failures);
    return failures == 0 ? 0 : 1;
}
