// Runtime for the standalone single-threaded filters. Slices and vectors
// follow the layouts used by the LLVM backend. No compression code lives here.
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <io.h>

#include "runtime.h"
typedef struct { uint8_t *base; size_t len, cap; } Vector;

// Free all temporary vectors and boxes after each operation, including
// failed output-size probes. Growing a vector leaves its old block alive.
typedef union Allocation Allocation;
union Allocation { Allocation *prev; max_align_t alignment; };
static Allocation *head;

void *rt_alloc(size_t bytes) {
    if (bytes > SIZE_MAX - sizeof(Allocation)) abort();
    Allocation *node = malloc(sizeof(Allocation) + bytes);
    if (!node) abort();
    node->prev = head;
    head = node;
    return node + 1;
}

void rt_reset(void) {
    while (head) {
        Allocation *node = head;
        head = node->prev;
        free(node);
    }
}

void rt_reserve(Vector *v, size_t n, size_t width) {
    if (n <= v->cap) return;
    if (v->cap <= SIZE_MAX / 2 && n < 2 * v->cap) n = 2 * v->cap;
    if (!width || n > SIZE_MAX / width) abort();
    uint8_t *p = rt_alloc(n * width);
    if (v->len) memcpy(p, v->base, v->len * width);
    v->base = p;
    v->cap = n;
}

void rt_append(Vector *v, const void *src, size_t n, size_t width) {
    if (!n) return;
    if (n > SIZE_MAX - v->len) abort();
    rt_reserve(v, v->len + n, width);
    void *place = v->base + v->len * width;
    if (src) memcpy(place, src, n * width);
    else memset(place, 0, n * width);
    v->len += n;
}

#ifndef BENCHMARK
#ifdef LEAN_ZIP
#define bound lean_zip_bound
#define encode lean_zip_encode
#define decode lean_zip_decode
#else
#define bound faster_bound
#define encode faster_encode
#define decode faster_decode
#endif

static int read_input(Slice *input) {
    size_t cap = 65536;
    input->base = malloc(cap);
    if (!input->base) return 1;
    for (;;) {
        if (input->len == cap) {
            if (cap > SIZE_MAX / 2) return 1;
            uint8_t *p = realloc(input->base, cap *= 2);
            if (!p) return 1;
            input->base = p;
        }
        size_t n = fread(input->base + input->len, 1, cap - input->len, stdin);
        if (!n) return ferror(stdin) != 0;
        input->len += n;
    }
}

static int filter(Slice input, int decompress, int raw, int level) {
    if (input.len > (SIZE_MAX - 65536) / 1032) return 1;
    size_t max = input.len * 1032;
    size_t cap = decompress ? input.len * 4 + 65536 : bound(input.len);
    for (;;) {
        Slice output = { malloc(cap), cap };
        if (!output.base) return 1;
        size_t used = 0;
        size_t n = decompress ? decode(&input, &output, raw, &used)
                              : encode(&input, level, &output, raw);
        rt_reset();
        if (decompress && n == SIZE_MAX - 1 && cap < max) {
            free(output.base);
            cap = cap > max / 2 ? max : cap * 2;
            continue;
        }
        int status = 0;
        if (n > cap || (decompress && raw && used != input.len)) status = 2;
        else if (fwrite(output.base, 1, n, stdout) != n || fflush(stdout)) status = 1;
        free(output.base);
        return status;
    }
}

int main(int argc, char **argv) {
    const char *name = strrchr(argv[0], '\\');
    name = name ? name + 1 : argv[0];
    const char *slash = strrchr(name, '/');
    if (slash) name = slash + 1;
    int decompress = strstr(name, "decompress") != NULL;
    int raw = 0, level = 6;
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--raw") == 0) raw = 1;
        else if (!decompress && (strcmp(argv[i],"10") == 0 ||
                (strlen(argv[i]) == 1 && argv[i][0] >= '0' && argv[i][0] <= '9')))
            level = atoi(argv[i]);
        else return 1;
    }
    if (_setmode(_fileno(stdin), _O_BINARY) < 0 ||
        _setmode(_fileno(stdout), _O_BINARY) < 0) return 1;
    Slice input = {0};
    int status = read_input(&input);
    if (!status) status = filter(input, decompress, raw, level);
    free(input.base);
    return status;
}
#endif
