#pragma once
#include <stdint.h>

// The few calls to ONNX Runtime that PaddleOCR.swift needs. The library is not linked: it is
// downloaded with the model, and opened from its path.

typedef struct OnnxModel OnnxModel;

/// Returns NULL, or what went wrong. The text stays valid until the next call.
const char *onnx_open(const char *library);
const char *onnx_load(const char *path, int threads, OnnxModel **model);
/// `output` is freed with `free`. `shape` has room for 8 sizes.
const char *onnx_run(OnnxModel *model, float *input, const int64_t *input_shape, int input_rank,
                     float **output, int64_t *shape, int *rank);
