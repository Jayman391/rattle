// Record the actual linked A64 words and native answers in one process.
#include <stdint.h>
#include <inttypes.h>
#include <stdio.h>
#include <string.h>

extern uint32_t probe(uint64_t a, uint64_t b);
extern const unsigned char probe_end[];

static void sample(uint64_t a, uint64_t b) {
    printf("%" PRIu64 " %" PRIu64 " %" PRIu32 "\n", a, b, probe(a, b));
}

static uint64_t next(void) {
    static uint64_t seed = UINT64_C(0x1522b8a7de53c019);
    seed = seed * UINT64_C(6364136223846793005) + 1;
    return seed;
}

int main(void) {
    uintptr_t begin = (uintptr_t)probe;
    uintptr_t end = (uintptr_t)probe_end;
    if (end <= begin || end - begin > 512 || (end - begin) % 4) return 1;
    for (uintptr_t p = begin; p < end; p += 4) {
        uint32_t w;
        memcpy(&w, (const void *)p, 4);
        printf("%" PRIu32 "%c", w, p + 4 == end ? '\n' : ' ');
    }
    const uint64_t edges[] = {0, 1, 0xff, 0x100, INT32_MAX, 0x80000000,
                              UINT32_MAX, UINT64_C(0xffffffff00000000), UINT64_MAX};
    for (size_t i = 0; i < sizeof(edges)/sizeof(edges[0]); ++i)
        for (size_t j = 0; j < sizeof(edges)/sizeof(edges[0]); ++j)
            sample(edges[i], edges[j]);
    for (int i = 0; i < 128; ++i) {
        uint64_t a = next();
        sample(a, next());
    }
    return 0;
}
