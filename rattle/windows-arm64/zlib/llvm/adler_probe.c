// Test the generated checksum object at both ends of a read-only mapping.
// An out-of-range access faults in this separate test process.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>
#include <stdio.h>

extern uint64_t checked_call(const uint8_t *, size_t);

static uint32_t reference(const uint8_t *p, size_t n) {
    uint32_t a = 1, b = 0;
    for (size_t i = 0; i < n; ++i) {
        a = (a + p[i]) % 65521;
        b = (b + a) % 65521;
    }
    return (b << 16) | a;
}

int main(void) {
    SYSTEM_INFO system;
    GetSystemInfo(&system);
    const size_t page = system.dwPageSize;
    const size_t limit = 8193;
    const size_t size = ((limit + page - 1) / page) * page;
    uint8_t *region = VirtualAlloc(NULL, size + 2 * page, MEM_RESERVE, PAGE_NOACCESS);
    if (!region) return 1;
    uint8_t *data = VirtualAlloc(region + page, size, MEM_COMMIT, PAGE_READWRITE);
    if (!data) return 1;
    uint32_t state = 17;
    for (size_t i = 0; i < size; ++i) {
        state = state * 1664525u + 1013904223u;
        data[i] = (uint8_t)(state >> 24);
    }
    DWORD old;
    if (!VirtualProtect(data, size, PAGE_READONLY, &old)) return 1;
    for (size_t n = 0; n <= limit; ++n) {
        for (int end = 0; end < 2; ++end) {
            const uint8_t *p = end ? data + size - n : data;
            const uint32_t expected = reference(p, n);
            const uint64_t actual = checked_call(p, n);
            if (actual != expected) {
                fprintf(stderr, "Adler-32 %s at length %zu against %s guard\n",
                        actual >> 32 ? "ABI failure" : "mismatch", n, end ? "upper" : "lower");
                return 2;
            }
        }
    }
    if (!VirtualFree(region, 0, MEM_RELEASE)) return 1;
    printf("Passed %zu guarded ARM64 checksum and register checks.\n", 2 * (limit + 1));
    return 0;
}
