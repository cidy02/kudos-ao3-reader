// ONNX Runtime glue for the Kokoro v1.0 ONNX model. See KudosKokoroOnnx.h.
//
// ONNX Runtime (MIT) comes from the `OnnxRuntimeKit` product of
// csukuangfj/onnxruntime-libs (linked on iOS only): a static
// `onnxruntime.framework` whose headers are included framework-style below,
// plus the C++ runtime and CoreML link settings it needs. Only the C API is used.

#include "KudosKokoroOnnx.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(__APPLE__)
#include <TargetConditionals.h>
#define KUDOS_ORT_PLATFORM_OK TARGET_OS_IOS
#else
#define KUDOS_ORT_PLATFORM_OK 1
#endif

#if KUDOS_ORT_PLATFORM_OK && __has_include(<onnxruntime/onnxruntime_c_api.h>)
#define KUDOS_HAS_ORT 1
#include <onnxruntime/onnxruntime_c_api.h>
#elif defined(__APPLE__) && TARGET_OS_IOS
// Deliberately loud, like the engine it serves: on iOS this is the only
// Kokoro fallback for the Core ML path, and compiling the stub would silently
// drop iOS 26 readers to Apple TTS.
#error "ONNX Runtime headers not found: link the OnnxRuntimeKit product (see docs/cleanroom/tts-onnx-xcodeproj.patch)"
#else
#define KUDOS_HAS_ORT 0
#endif

static void kudos_set_error(char *error, size_t capacity, const char *message) {
    if (error == NULL || capacity == 0) return;
    snprintf(error, capacity, "%s", message ? message : "unknown error");
}

#if KUDOS_HAS_ORT

struct KudosKokoroOnnx {
    const OrtApi *api;
    OrtEnv *env;
    OrtSession *session;
    OrtMemoryInfo *memoryInfo;
    // Input/output names read from the model, so an export that calls the
    // token input `input_ids` instead of `tokens` still loads. Those exports
    // also differ in the speed input's element type (float in the Kokoro
    // v1.0 release, int32 in some community exports), so that is read too
    // and the speed tensor is built to match.
    char *tokensName;
    char *styleName;
    char *speedName;
    char *outputName;
    ONNXTensorElementDataType speedType;
};

static const OrtApi *kudos_api(void) {
    const OrtApiBase *base = OrtGetApiBase();
    return base ? base->GetApi(ORT_API_VERSION) : NULL;
}

/// Consumes `status`. Returns 0 for success (NULL status), else 1 with
/// `error` filled from ONNX Runtime's message.
static int kudos_check(const OrtApi *api, OrtStatus *status, char *error, size_t capacity) {
    if (status == NULL) return 0;
    kudos_set_error(error, capacity, api->GetErrorMessage(status));
    api->ReleaseStatus(status);
    return 1;
}

/// Copies a name ONNX Runtime allocated, then frees the original.
static char *kudos_take_name(const OrtApi *api, OrtAllocator *allocator, char *name) {
    size_t length = strlen(name) + 1;
    char *copy = malloc(length);
    if (copy) memcpy(copy, name, length);
    OrtStatus *status = api->AllocatorFree(allocator, name);
    if (status) api->ReleaseStatus(status);
    return copy;
}

int KudosKokoroOnnxIsAvailable(void) {
    return kudos_api() != NULL;
}

void KudosKokoroOnnxDestroy(KudosKokoroOnnx *handle) {
    if (handle == NULL) return;
    const OrtApi *api = handle->api;
    if (handle->memoryInfo) api->ReleaseMemoryInfo(handle->memoryInfo);
    if (handle->session) api->ReleaseSession(handle->session);
    if (handle->env) api->ReleaseEnv(handle->env);
    free(handle->tokensName);
    free(handle->styleName);
    free(handle->speedName);
    free(handle->outputName);
    free(handle);
}

/// The element type of input `index` (or of output `index` when `isOutput`). Fails if it is not a tensor.
static int kudos_element_type(
    const OrtApi *api,
    const OrtSession *session,
    size_t index,
    int isOutput,
    ONNXTensorElementDataType *out,
    char *error,
    size_t capacity
) {
    OrtTypeInfo *typeInfo = NULL;
    OrtStatus *status = isOutput ? api->SessionGetOutputTypeInfo(session, index, &typeInfo)
                                 : api->SessionGetInputTypeInfo(session, index, &typeInfo);
    if (kudos_check(api, status, error, capacity)) {
        return 1;
    }
    // Borrowed from `typeInfo`: not released separately.
    const OrtTensorTypeAndShapeInfo *tensorInfo = NULL;
    int failed = kudos_check(api, api->CastTypeInfoToTensorInfo(typeInfo, &tensorInfo), error, capacity);
    if (!failed && tensorInfo == NULL) {
        kudos_set_error(error, capacity, isOutput ? "Kokoro model output is not a tensor"
                                                  : "Kokoro model input is not a tensor");
        failed = 1;
    }
    if (!failed) {
        failed = kudos_check(api, api->GetTensorElementType(tensorInfo, out), error, capacity);
    }
    api->ReleaseTypeInfo(typeInfo);
    return failed;
}

/// Reads the model's input names. The style and speed inputs are matched by
/// name; whatever else remains is the token input. Also reads the element
/// types the run has to match: the tokens must be int64 (Kudos passes int64
/// ids), the speed may be float, double, int32 or int64.
static int kudos_read_names(KudosKokoroOnnx *handle, char *error, size_t capacity) {
    const OrtApi *api = handle->api;
    OrtAllocator *allocator = NULL;
    if (kudos_check(api, api->GetAllocatorWithDefaultOptions(&allocator), error, capacity)) return 1;

    size_t inputCount = 0;
    if (kudos_check(api, api->SessionGetInputCount(handle->session, &inputCount), error, capacity)) return 1;
    if (inputCount != 3) {
        kudos_set_error(error, capacity, "Kokoro model must have exactly three inputs");
        return 1;
    }
    size_t tokensIndex = 0;
    size_t speedIndex = 0;
    for (size_t index = 0; index < inputCount; index++) {
        char *name = NULL;
        if (kudos_check(api, api->SessionGetInputName(handle->session, index, allocator, &name),
                        error, capacity)) {
            return 1;
        }
        char *copy = kudos_take_name(api, allocator, name);
        if (copy == NULL) {
            kudos_set_error(error, capacity, "out of memory");
            return 1;
        }
        if (strstr(copy, "style") != NULL && handle->styleName == NULL) {
            handle->styleName = copy;
        } else if (strstr(copy, "speed") != NULL && handle->speedName == NULL) {
            handle->speedName = copy;
            speedIndex = index;
        } else if (handle->tokensName == NULL) {
            handle->tokensName = copy;
            tokensIndex = index;
        } else {
            free(copy);
        }
    }
    if (!handle->tokensName || !handle->styleName || !handle->speedName) {
        kudos_set_error(error, capacity, "Kokoro model inputs are not tokens/style/speed");
        return 1;
    }

    ONNXTensorElementDataType tokensType = ONNX_TENSOR_ELEMENT_DATA_TYPE_UNDEFINED;
    if (kudos_element_type(api, handle->session, tokensIndex, 0, &tokensType, error, capacity)) {
        return 1;
    }
    if (tokensType != ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64) {
        kudos_set_error(error, capacity, "Kokoro model token input is not int64");
        return 1;
    }
    if (kudos_element_type(api, handle->session, speedIndex, 0, &handle->speedType, error, capacity)) {
        return 1;
    }
    switch (handle->speedType) {
        case ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT:
        case ONNX_TENSOR_ELEMENT_DATA_TYPE_DOUBLE:
        case ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32:
        case ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64:
            break;
        default:
            kudos_set_error(error, capacity,
                            "Kokoro model speed input is not float, double, int32 or int64");
            return 1;
    }

    // The run copies output 0 out as float32 samples, so a model whose first output is anything else (a
    // side-loaded export with float16 or int16 audio) is refused here rather than read past its end.
    ONNXTensorElementDataType outputType = ONNX_TENSOR_ELEMENT_DATA_TYPE_UNDEFINED;
    if (kudos_element_type(api, handle->session, 0, 1, &outputType, error, capacity)) {
        return 1;
    }
    if (outputType != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT) {
        kudos_set_error(error, capacity, "Kokoro model audio output is not float32");
        return 1;
    }

    char *output = NULL;
    if (kudos_check(api, api->SessionGetOutputName(handle->session, 0, allocator, &output),
                    error, capacity)) {
        return 1;
    }
    handle->outputName = kudos_take_name(api, allocator, output);
    if (handle->outputName == NULL) {
        kudos_set_error(error, capacity, "out of memory");
        return 1;
    }
    return 0;
}

KudosKokoroOnnx *KudosKokoroOnnxCreate(
    const char *modelPath,
    int numThreads,
    int useCoreML,
    char *error,
    size_t errorCapacity
) {
    const OrtApi *api = kudos_api();
    if (api == NULL) {
        kudos_set_error(error, errorCapacity, "ONNX Runtime API version unavailable");
        return NULL;
    }
    if (modelPath == NULL) {
        kudos_set_error(error, errorCapacity, "missing model path");
        return NULL;
    }
    KudosKokoroOnnx *handle = calloc(1, sizeof(KudosKokoroOnnx));
    if (handle == NULL) {
        kudos_set_error(error, errorCapacity, "out of memory");
        return NULL;
    }
    handle->api = api;

    OrtSessionOptions *options = NULL;
    int failed =
        kudos_check(api, api->CreateEnv(ORT_LOGGING_LEVEL_WARNING, "kudos-kokoro", &handle->env),
                    error, errorCapacity)
        || kudos_check(api, api->CreateSessionOptions(&options), error, errorCapacity)
        || kudos_check(api, api->SetIntraOpNumThreads(options, numThreads > 0 ? numThreads : 1),
                       error, errorCapacity)
        || kudos_check(api, api->SetSessionGraphOptimizationLevel(options, ORT_ENABLE_ALL),
                       error, errorCapacity);

    if (!failed && useCoreML) {
        // CPUAndGPU, not ALL: the same routing as the app's other Core ML
        // model (BART G2P). It only keeps the Neural Engine out; Core ML can
        // still fall back to the CPU (BNNS), so the iOS 26 libBNNS SIGSEGV
        // path (FluidAudio #817/#844) is not ruled out by this setting.
        const char *keys[] = {"MLComputeUnits"};
        const char *values[] = {"CPUAndGPU"};
        failed = kudos_check(
            api,
            api->SessionOptionsAppendExecutionProvider(options, "CoreML", keys, values, 1),
            error, errorCapacity
        );
    }
    if (!failed) {
        failed = kudos_check(api, api->CreateSession(handle->env, modelPath, options, &handle->session),
                             error, errorCapacity);
    }
    if (options) api->ReleaseSessionOptions(options);
    if (!failed) {
        failed = kudos_check(
            api,
            api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &handle->memoryInfo),
            error, errorCapacity
        );
    }
    if (!failed) {
        failed = kudos_read_names(handle, error, errorCapacity);
    }
    if (failed) {
        KudosKokoroOnnxDestroy(handle);
        return NULL;
    }
    return handle;
}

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
) {
    if (outSamples) *outSamples = NULL;
    if (outCount) *outCount = 0;
    if (handle == NULL || tokens == NULL || style == NULL || outSamples == NULL
        || outCount == NULL || tokenCount == 0 || styleCount == 0
        || !(speed > 0.0f && speed <= 16.0f)) { // also rejects NaN, so the integer casts below are defined
        kudos_set_error(error, errorCapacity, "invalid Kokoro run arguments");
        return 1;
    }
    const OrtApi *api = handle->api;

    int64_t tokenShape[2] = {1, (int64_t)tokenCount};
    int64_t styleShape[2] = {1, (int64_t)styleCount};
    int64_t speedShape[1] = {1};
    // The speed tensor in the model's own element type. An integer speed
    // input can only take whole speeds: round to the nearest, at least 1.
    int64_t wholeSpeed = speed < 1.5f ? 1 : (int64_t)(speed + 0.5f);
    union {
        float f;
        double d;
        int32_t i32;
        int64_t i64;
    } speedValue;
    size_t speedBytes = sizeof(float);
    switch (handle->speedType) {
        case ONNX_TENSOR_ELEMENT_DATA_TYPE_DOUBLE:
            speedValue.d = (double)speed;
            speedBytes = sizeof(double);
            break;
        case ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32:
            speedValue.i32 = (int32_t)wholeSpeed;
            speedBytes = sizeof(int32_t);
            break;
        case ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64:
            speedValue.i64 = wholeSpeed;
            speedBytes = sizeof(int64_t);
            break;
        default:
            speedValue.f = speed;
            break;
    }

    OrtValue *inputs[3] = {NULL, NULL, NULL};
    OrtValue *output = NULL;
    int failed =
        kudos_check(api, api->CreateTensorWithDataAsOrtValue(
                             handle->memoryInfo, (void *)tokens, tokenCount * sizeof(int64_t),
                             tokenShape, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &inputs[0]),
                    error, errorCapacity)
        || kudos_check(api, api->CreateTensorWithDataAsOrtValue(
                                handle->memoryInfo, (void *)style, styleCount * sizeof(float),
                                styleShape, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputs[1]),
                       error, errorCapacity)
        || kudos_check(api, api->CreateTensorWithDataAsOrtValue(
                                handle->memoryInfo, &speedValue, speedBytes,
                                speedShape, 1, handle->speedType, &inputs[2]),
                       error, errorCapacity);

    if (!failed) {
        const char *inputNames[3] = {handle->tokensName, handle->styleName, handle->speedName};
        const char *outputNames[1] = {handle->outputName};
        failed = kudos_check(
            api,
            api->Run(handle->session, NULL, inputNames, (const OrtValue *const *)inputs, 3,
                     outputNames, 1, &output),
            error, errorCapacity
        );
    }

    if (!failed) {
        OrtTensorTypeAndShapeInfo *info = NULL;
        size_t count = 0;
        float *data = NULL;
        ONNXTensorElementDataType outputType = ONNX_TENSOR_ELEMENT_DATA_TYPE_UNDEFINED;
        failed = kudos_check(api, api->GetTensorTypeAndShape(output, &info), error, errorCapacity);
        if (!failed) {
            failed = kudos_check(api, api->GetTensorShapeElementCount(info, &count), error,
                                 errorCapacity)
                || kudos_check(api, api->GetTensorElementType(info, &outputType), error, errorCapacity);
            api->ReleaseTensorTypeAndShapeInfo(info);
        }
        // Checked again on the value itself: the samples are copied as count float32 values.
        if (!failed && outputType != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT) {
            kudos_set_error(error, errorCapacity, "Kokoro model audio output is not float32");
            failed = 1;
        }
        if (!failed && count > SIZE_MAX / sizeof(float)) {
            kudos_set_error(error, errorCapacity, "Kokoro model returned too many audio samples");
            failed = 1;
        }
        if (!failed) {
            failed = kudos_check(api, api->GetTensorMutableData(output, (void **)&data), error,
                                 errorCapacity);
        }
        if (!failed && (count == 0 || data == NULL)) {
            // Success always hands back samples: an empty output is an error,
            // not a NULL buffer the caller would have to special-case.
            kudos_set_error(error, errorCapacity, "Kokoro model returned no audio samples");
            failed = 1;
        }
        if (!failed) {
            float *copy = malloc(count * sizeof(float));
            if (copy == NULL) {
                kudos_set_error(error, errorCapacity, "out of memory");
                failed = 1;
            } else {
                memcpy(copy, data, count * sizeof(float));
                *outSamples = copy;
                *outCount = count;
            }
        }
    }

    for (int index = 0; index < 3; index++) {
        if (inputs[index]) api->ReleaseValue(inputs[index]);
    }
    if (output) api->ReleaseValue(output);
    return failed;
}

void KudosKokoroOnnxFreeSamples(float *samples) {
    free(samples);
}

#else  // !KUDOS_HAS_ORT

int KudosKokoroOnnxIsAvailable(void) {
    return 0;
}

KudosKokoroOnnx *KudosKokoroOnnxCreate(
    const char *modelPath,
    int numThreads,
    int useCoreML,
    char *error,
    size_t errorCapacity
) {
    (void)modelPath;
    (void)numThreads;
    (void)useCoreML;
    kudos_set_error(error, errorCapacity, "ONNX Runtime is not linked into this build");
    return NULL;
}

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
) {
    (void)handle;
    (void)tokens;
    (void)tokenCount;
    (void)style;
    (void)styleCount;
    (void)speed;
    if (outSamples) *outSamples = NULL;
    if (outCount) *outCount = 0;
    kudos_set_error(error, errorCapacity, "ONNX Runtime is not linked into this build");
    return 1;
}

void KudosKokoroOnnxFreeSamples(float *samples) {
    free(samples);
}

void KudosKokoroOnnxDestroy(KudosKokoroOnnx *handle) {
    (void)handle;
}

#endif
