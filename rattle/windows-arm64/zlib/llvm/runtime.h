#pragma once
#include <stddef.h>
#include <stdint.h>

typedef struct { uint8_t *base; size_t len; } Slice;

// Call rt_reset after each operation. The caller owns the two slices.
void rt_reset(void);
#define DECLARE_CODEC(variant) \
    size_t variant##_bound(size_t n); \
    size_t variant##_encode(Slice *input, uint8_t level, Slice *output, int raw); \
    size_t variant##_decode(Slice *input, Slice *output, int raw, size_t *consumed)
DECLARE_CODEC(faster);
DECLARE_CODEC(lean_zip);
