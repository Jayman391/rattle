// Same rotation, warmup and CSV schema as ../bench.rs. Link only this
// benchmark against the reference libraries. Time one whole-buffer call.
#include "runtime.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include <windows.h>

int prepare(int level);
void finish(void);
size_t baseline(int fast, int level, const uint8_t *, size_t, uint8_t *, size_t);

enum { ROOM = 64 << 20 };
static const char *names[] = {"Faster", "LeanZip", "Zlib", "Libdeflate"};
static uint8_t *input, *encoded, *decoded;
static int level, trial;
static LARGE_INTEGER frequency;

#define CHECK(test) do { if (!(test)) { \
    fprintf(stderr, "benchmark check failed on line %d: %s\n", __LINE__, #test); exit(1); \
} } while (0)

static size_t run(int codec, int amount, Slice in, Slice out) {
    if (codec >= 2)
        return baseline(codec == 3, amount, in.base, in.len, out.base, out.len);
    size_t used, n;
    if (amount)
        n = (codec ? lean_zip_encode : faster_encode)(&in, amount, &out, 0);
    else
        n = (codec ? lean_zip_decode : faster_decode)(&in, &out, 0, &used);
    rt_reset();
    return n;
}

static int64_t now(void) {
    LARGE_INTEGER tick;
    QueryPerformanceCounter(&tick);
    return tick.QuadPart;
}

static void record(const wchar_t *file, size_t size, size_t n, int encoder,
                   const char *task, int codec, int64_t ticks) {
    const int64_t ns = ticks * 1000000000LL / frequency.QuadPart;
    CHECK(ns > 0);
    printf("%d,%ls,%zu,%zu,%d,%s,%s,%s,%lld\n", trial, file, size, n, level,
           names[encoder], task, names[codec], (long long)ns);
}

static void compare(const wchar_t *file, size_t size, int index) {
    CHECK(faster_bound(size) <= ROOM && lean_zip_bound(size) <= ROOM);
    for (int i = 0; i < 4; ++i) {
        int encoder = (trial + index + i) % 4;
        int64_t start = now();
        size_t n = run(encoder, level, (Slice){input, size}, (Slice){encoded, ROOM});
        int64_t ticks = now() - start;
        CHECK(n && n <= ROOM);
        if (file) record(file, size, n, encoder, "encode", encoder, ticks);
        for (int j = 0; j < 4; ++j) {
            int decoder = (trial + index + encoder + j) % 4;
            memset(decoded, 0xa5, size);
            Slice src = {encoded, n}, dst = {decoded, ROOM};
            start = now();
            size_t len = run(decoder, 0, src, dst);
            ticks = now() - start;
            CHECK(len == size && memcmp(input, decoded, size) == 0);
            if (file) record(file, size, n, encoder, "decode", decoder, ticks);
            else {
                encoded[n - 1] ^= 1;
                CHECK(run(decoder, 0, src, dst) > ROOM);
                encoded[n - 1] ^= 1;
            }
        }
    }
}

int wmain(int argc, wchar_t **argv) {
    CHECK(argc >= 4);
    trial = _wtoi(argv[1]);
    level = _wtoi(argv[2]);
    CHECK(trial > 0 && level > 0 && level <= 9 && prepare(level));
    CHECK(QueryPerformanceFrequency(&frequency));
    input = malloc(ROOM);
    encoded = malloc(ROOM);
    decoded = malloc(ROOM);
    CHECK(input && encoded && decoded);
    memset(encoded, 1, ROOM);
    memset(decoded, 1, ROOM);
    uint32_t state = 1234567;
    const size_t sizes[] = {0, 1, 15, 32, 32768, 65535, 65536, 131073};
    for (int i = 0; i < 131073; ++i) {
        state = state * 1664525u + 1013904223u;
        input[i] = state >> 24;
    }
    for (size_t i = 0; i < sizeof(sizes) / sizeof(*sizes); ++i) compare(NULL, sizes[i], 0);
    for (int i = 0; i < 180000; ++i) input[i] = "abc123"[i % 6];
    compare(NULL, 180000, 0);

    for (int i = 0; i < argc - 3; ++i) {
        const wchar_t *path = argv[3 + (i + trial) % (argc - 3)];
        FILE *f = _wfopen(path, L"rb");
        CHECK(f);
        size_t size = fread(input, 1, ROOM, f);
        CHECK(size && size < ROOM && feof(f) && !ferror(f));
        fclose(f);
        const wchar_t *name = wcsrchr(path, L'\\');
        compare(name ? name + 1 : path, size, i);
    }
    free(decoded);
    free(encoded);
    free(input);
    finish();
    return 0;
}
