// Single-threaded benchmark. Reuse C state outside the timed calls as in
// examples/zlib/benchmark/drivers. A failed operation returns SIZE_MAX.
#include <stdint.h>
#include <limits.h>
#include <libdeflate.h>
#include <zlib.h>

static z_stream enc[10], dec;
static struct libdeflate_compressor *fast[10];
static struct libdeflate_decompressor *reader;

int prepare(int level) {
    if (level < 1 || level > 9) return 0;
    if (!reader) {
        reader = libdeflate_alloc_decompressor();
        if (!reader || inflateInit(&dec) != Z_OK) return 0;
    }
    fast[level] = libdeflate_alloc_compressor(level);
    return fast[level] && deflateInit(&enc[level], level) == Z_OK;
}

void finish(void) {
    for (int i = 1; i <= 9; i++) {
        if (fast[i]) {
            deflateEnd(&enc[i]);
            libdeflate_free_compressor(fast[i]);
        }
    }
    inflateEnd(&dec);
    libdeflate_free_decompressor(reader);
}

// A level of zero requests decompression.
size_t baseline(int use_fast, int level, const uint8_t *src, size_t n,
                uint8_t *dst, size_t capacity) {
    if (n > UINT_MAX || capacity > UINT_MAX || level < 0 || level > 9)
        return SIZE_MAX;
    if (use_fast) {
        size_t used, written;
        if (level) {
            written = libdeflate_zlib_compress(fast[level], src, n, dst, capacity);
            return written ? written : SIZE_MAX;
        }
        if (libdeflate_zlib_decompress_ex(reader, src, n, dst, capacity, &used,
                                        &written) != LIBDEFLATE_SUCCESS || used != n)
            return SIZE_MAX;
        return written;
    }
    z_stream *s = level ? &enc[level] : &dec;
    if ((level ? deflateReset(s) : inflateReset(s)) != Z_OK) return SIZE_MAX;
    s->next_in = (Bytef *)src;
    s->avail_in = (uInt)n;
    s->next_out = dst;
    s->avail_out = (uInt)capacity;
    int status = level ? deflate(s, Z_FINISH) : inflate(s, Z_FINISH);
    return status == Z_STREAM_END && !s->avail_in ? s->total_out : SIZE_MAX;
}
