// SPDX-License-Identifier: Apache-2.0

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>

extern uint64_t compute(uint64_t a, uint64_t b);

static uint64_t expected(uint64_t a, uint64_t b) {
#if defined(TEST_mixed)
    return (a & UINT64_C(0x0123456789abcdef)) | (b & (a ^ UINT64_C(0x9e3779b97f4a7c15)));
#elif defined(TEST_arithmetic)
    // The product before subtraction is between 2^32 - 1 and 2^64 - 2^32.
    return (a & UINT32_MAX) * UINT32_MAX + (UINT32_MAX - (b & UINT32_MAX));
#else
#error Select a test case
#endif
}

static void check(uint64_t a, uint64_t b) {
    uint64_t want = expected(a, b);
    uint64_t got = compute(a, b);
    if (got != want) {
        fprintf(stderr, "compute(%#" PRIx64 ", %#" PRIx64 ") returned %#" PRIx64
                        ", expected %#" PRIx64 "\n", a, b, got, want);
        exit(EXIT_FAILURE);
    }
}

static uint64_t next_word(void) {
    static uint64_t x = UINT64_C(0x243f6a8885a308d3);
    x ^= x << 13;
    x ^= x >> 7;
    x ^= x << 17;
    return x;
}

int main(void) {
    const uint64_t edges[] = {
        0, 1, UINT32_MAX, UINT64_C(1) << 32, INT64_MAX, UINT64_C(1) << 63, UINT64_MAX
    };
    const size_t n = sizeof edges / sizeof edges[0];
    for (size_t i = 0; i < n; ++i)
        for (size_t j = 0; j < n; ++j)
            check(edges[i], edges[j]);
    for (int i = 0; i < 4096; ++i) {
        uint64_t a = next_word();
        check(a, next_word());
    }
    printf("Passed %zu boundary pairs and 4096 pseudorandom pairs\n", n * n);
    return 0;
}
