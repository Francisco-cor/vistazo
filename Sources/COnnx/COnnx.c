#include "COnnx.h"
#include "onnxruntime/onnxruntime_c_api.h"
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct OnnxModel {
    OrtSession *session;
    char *input, *output;
};

static const OrtApi *api;
static OrtEnv *env;
static char message[1024];

static const char *failed(OrtStatus *status) {
    if (!status) return NULL;
    snprintf(message, sizeof message, "%s", api->GetErrorMessage(status));
    api->ReleaseStatus(status);
    return message;
}
#define TRY(call) do { const char *e = failed(call); if (e) { error = e; goto end; } } while (0)

const char *onnx_open(const char *library) {
    void *handle = dlopen(library, RTLD_NOW | RTLD_LOCAL);
    if (!handle) { snprintf(message, sizeof message, "%s", dlerror()); return message; }
    const OrtApiBase *(*base)(void) = (const OrtApiBase *(*)(void))dlsym(handle, "OrtGetApiBase");
    api = base ? base()->GetApi(ORT_API_VERSION) : NULL;
    if (!api) return "This is not the expected version of ONNX Runtime.";
    const char *error = failed(api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "vistazo", &env));
    // This version sends nothing on macOS; it is for the day that a newer one is used.
    return error ? error : failed(api->DisableTelemetryEvents(env));
}

const char *onnx_load(const char *path, int threads, OnnxModel **model) {
    const char *error = NULL;
    OrtSessionOptions *options = NULL;
    OrtAllocator *allocator = NULL;
    char *name = NULL;
    OnnxModel *m = calloc(1, sizeof *m);
    TRY(api->CreateSessionOptions(&options));
    TRY(api->SetIntraOpNumThreads(options, threads));
    TRY(api->SetSessionGraphOptimizationLevel(options, ORT_ENABLE_ALL));
    TRY(api->CreateSession(env, path, options, &m->session));
    TRY(api->GetAllocatorWithDefaultOptions(&allocator));
    TRY(api->SessionGetInputName(m->session, 0, allocator, &name));
    m->input = strdup(name);
    allocator->Free(allocator, name);
    TRY(api->SessionGetOutputName(m->session, 0, allocator, &name));
    m->output = strdup(name);
    allocator->Free(allocator, name);
    *model = m;
end:
    if (options) api->ReleaseSessionOptions(options);
    return error;
}

const char *onnx_run(OnnxModel *model, float *input, const int64_t *input_shape, int input_rank,
                     float **output, int64_t *shape, int *rank) {
    const char *error = NULL;
    OrtMemoryInfo *memory = NULL;
    OrtValue *in = NULL, *out = NULL;
    OrtTensorTypeAndShapeInfo *info = NULL;
    const char *inputs[] = { model->input }, *outputs[] = { model->output };
    size_t count = 1, dimensions = 0;
    float *data = NULL;
    for (int i = 0; i < input_rank; i++) count *= (size_t)input_shape[i];

    TRY(api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &memory));
    TRY(api->CreateTensorWithDataAsOrtValue(memory, input, count * sizeof(float), input_shape, (size_t)input_rank,
                                            ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in));
    TRY(api->Run(model->session, NULL, inputs, (const OrtValue *const *)&in, 1, outputs, 1, &out));
    TRY(api->GetTensorTypeAndShape(out, &info));
    TRY(api->GetDimensionsCount(info, &dimensions));
    if (dimensions > 8) { error = "Unexpected output."; goto end; }
    TRY(api->GetDimensions(info, shape, dimensions));
    TRY(api->GetTensorShapeElementCount(info, &count));
    TRY(api->GetTensorMutableData(out, (void **)&data));
    *rank = (int)dimensions;
    *output = malloc(count * sizeof(float));
    memcpy(*output, data, count * sizeof(float));
end:
    if (info) api->ReleaseTensorTypeAndShapeInfo(info);
    if (out) api->ReleaseValue(out);
    if (in) api->ReleaseValue(in);
    if (memory) api->ReleaseMemoryInfo(memory);
    return error;
}
