// Invoke the optimized ARM64 routines through test-only assembler aliases.
// Build a prefix oracle from canonical code numbers, independently of the
// cumulative thresholds and the two-level lookup used by the filters.
#include <stdint.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    uint8_t lengths[288];
    size_t symbols;
    uint32_t used[16];
    uint16_t first[17], sorted[288], words[288];
} Code;
typedef struct { uint8_t total, before; uint16_t symbol; } Entry;
typedef struct { Code code; Entry root[2048], subs[288][16]; } Table;
typedef struct {
    size_t first;
    const uint16_t *bases;
    size_t bases_len;
    const uint8_t *extras;
    size_t extras_len;
} Numbers;
_Static_assert(offsetof(Code, used) == 296 && offsetof(Code, first) == 360 &&
               offsetof(Code, sorted) == 394 && offsetof(Code, words) == 970 &&
               offsetof(Table, root) == 1552 && offsetof(Table, subs) == 9744, "unexpected layout");

extern void probe_set(Code *, const uint8_t *, size_t);
#ifdef LEAN_ZIP
extern void probe_fill(Table *, const Numbers *);
#else
extern void probe_find(size_t result[2], const Code *, uint64_t);
#endif

static Table table;
static Entry expected[32768];
static unsigned cases, prefixes;
#define CHECK(test) do { if (!(test)) { \
    fprintf(stderr, "Huffman case %u, line %d failed: %s\n", cases, __LINE__, #test); \
    exit(1); } } while (0)

static unsigned reverse(unsigned x, unsigned bits) {
    unsigned out = 0;
    for (; bits; --bits, x >>= 1) out = 2 * out + (x & 1);
    return out;
}

static void check(const uint8_t *lengths, unsigned n) {
    ++cases;
    memset(&table, 0, sizeof(table));
    Code *c = &table.code;
    probe_set(c, lengths, n);
    CHECK(c->symbols == n && !memcmp(c->lengths, lengths, n));
    unsigned freq[16] = {0}, used = 0;
    for (unsigned v = 0; v < n; ++v) ++freq[lengths[v]];
    unsigned slot = freq[0];
    CHECK(c->used[0] == 0);
    for (unsigned len = 1; len <= 15; ++len) {
        CHECK(c->first[len] == slot);
        slot += freq[len];
        used += freq[len] << (15 - len);
        CHECK(c->used[len] == used);
    }
    CHECK(c->first[16] == n);
    if (used > 32768) {
        for (unsigned j = 0; j < 288; ++j) CHECK(!c->sorted[j] && !c->words[j]);
        return;
    }

    // Exercise both the "before" and extra-bit fields with a deterministic
    // synthetic number alphabet. The first three symbols take no extra bits.
    uint8_t extras[288];
    for (unsigned i = 0; i < 288; ++i) extras[i] = (uint8_t)(i % 14);
    for (unsigned i = 0; i < 32768; ++i) expected[i] = (Entry){0, 0, 511};
    unsigned code = 0;
    slot = freq[0];
    for (unsigned len = 1; len <= 15; ++len) {
        code *= 2;
        for (unsigned v = 0; v < n; ++v) {
            if (lengths[v] != len) continue;
            unsigned bits = reverse(code++, len);
            CHECK(c->sorted[slot] == v && c->words[slot] == bits);
            ++slot;
            unsigned total = len + (v < 3 ? 0 : extras[v - 3]);
            for (unsigned i = bits; i < 32768; i += 1u << len) {
                CHECK(expected[i].symbol == 511);
                expected[i] = (Entry){(uint8_t)total, (uint8_t)len, (uint16_t)v};
            }
        }
    }
#ifdef LEAN_ZIP
    const Numbers numbers = {3, NULL, 0, extras, sizeof(extras)};
    probe_fill(&table, &numbers);
#endif
    for (unsigned i = 0; i < 32768; ++i) {
        Entry want = expected[i];
#ifdef LEAN_ZIP
        Entry got = table.root[i & 2047];
        if (got.symbol >= 512) {
            CHECK(got.symbol < 800);
            got = table.subs[got.symbol - 512][i >> 11];
        }
        CHECK(got.symbol == want.symbol && got.before == want.before && got.total == want.total);
#else
        size_t pair[2] = {SIZE_MAX, SIZE_MAX};
        probe_find(pair, c, UINT64_C(0xba98765432108000) | i);
        CHECK(pair[0] == (want.before ? want.symbol : 0) && pair[1] == want.before);
#endif
        ++prefixes;
    }
}

int main(void) {
    uint8_t lengths[288] = {0};
    check(lengths, 0);
    check(lengths, 288);
    lengths[2] = 1;
    check(lengths, 32);
    check((const uint8_t[]){1, 1, 1}, 3);
    check((const uint8_t[]){2, 0, 1, 2}, 4);
    check((const uint8_t[]){15, 3, 0, 3, 15, 2, 15}, 7);
    memset(lengths, 5, 32);
    check(lengths, 32);
    for (unsigned i = 0; i < 288; ++i)
        lengths[i] = i < 144 ? 8 : i < 256 ? 9 : i < 280 ? 7 : 8;
    check(lengths, 288);
    // A complete, maximally deep code, then incomplete long-code tables
    // at every width including multiple subtables and unassigned prefixes.
    for (unsigned i = 0; i < 15; ++i) lengths[i] = (uint8_t)(i + 1);
    lengths[15] = 15;
    check(lengths, 16);
    for (unsigned len = 9; len <= 15; ++len) {
        memset(lengths, len, sizeof(lengths));
        check(lengths, 288);
    }
    printf("Passed %u native Huffman construction cases and %u prefix checks.\n", cases, prefixes);
    return 0;
}
