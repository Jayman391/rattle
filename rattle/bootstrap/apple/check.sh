#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Pass the UDID of an available iOS simulator. No app installation is needed.
set -euo pipefail
: "${1:?usage: check.sh SIMULATOR_UDID}"
sim_udid=$1
cd "$(dirname "$0")"
work=$(mktemp -d)
cleanup() {
  if [ -n "${runner:-}" ]; then
    # Do not leave a suspended child behind if PID discovery fails.
    pkill -CONT -P "$runner" -f '/ios-simulator-pid$' || kill "$runner" 2>/dev/null || true
    wait "$runner" || true
  fi
  rm -rf "$work"
}
runner=
trap cleanup EXIT

cat > "$work/main.rt" <<'PROGRAM'
fn twice(n: u8) -> u8 { n + n }
fn main() -> u8 { twice(21) }
PROGRAM

cat > "$work/pid.rt" <<'PROGRAM'
fn current() -> u32 { (unsafe { core::darwin::getpid() }) as u32 }
fn main() -> u8 {
    let pid = current();
    if pid > 7 { ((pid ^ 7) & 255) as u8 } else { 0 }
}
PROGRAM

cat > "$work/write.rt" <<'PROGRAM'
fn main() -> u8 {
    let n = unsafe { core::darwin::write(1, &raw const b"OK\n"[0], 3) };
    if n == 3 { 0 } else if n == -1 { 2 } else { 1 }
}
PROGRAM

cat > "$work/rich_main.rt" <<'PROGRAM'
#[derive(Copy)]
struct Pair { a: i32, b: u16 }

#[derive(Copy)]
enum Tag {
    Empty,
    Small(u8),
    Wide(Pair),
}

fn id_val<T: Copy>(x: T) -> T { x }

fn eval_tag(t: Tag) -> i32 {
    match t {
        Tag::Empty => 0,
        Tag::Small(v) => v as i32,
        Tag::Wide(p) => core::intrinsics::wrapping_add(p.a, p.b as i32),
    }
}

fn check_opt(x: i32) -> Option<i32> {
    if x < 0 { None } else { Some(x) }
}

fn check_res(x: i32) -> Result<i32, u8> {
    if x == 0 { Err(9u8) } else { Ok(x) }
}

fn main() -> u8 {
    let sz = core::mem::size_of::<Pair>();
    let al = core::mem::align_of::<Pair>();
    let p = Pair { a: -12i32, b: 30u16 };
    let t = if sz >= al { id_val(Tag::Wide(p)) } else { Tag::Small(1u8) };
    let mut acc = core::hint::black_box(
        core::hint::select_unpredictable(sz >= al, eval_tag(t), 0i32),
    );
    let mut i = 0u32;
    while i < 4u32 {
        acc = core::intrinsics::wrapping_add(acc, i as i32);
        i = i + 1u32;
    }
    loop {
        if acc >= 20i32 { break; }
        acc = acc + 1i32;
    }
    let from_opt = match check_opt(acc) {
        Some(v) => v,
        None => 0i32,
    };
    let from_res = match check_res(from_opt) {
        Ok(v) => v,
        Err(e) => e as i32,
    };
    ((from_res + (sz as i32) + (al as i32)) & 255i32) as u8
}
PROGRAM

cat > "$work/multicall.rt" <<'PROGRAM'
fn write_chunk(data: *const u8, len: usize) -> isize {
    unsafe { core::darwin::write(1, data, len) }
}
fn main() -> u8 {
    let pid = unsafe { core::darwin::getpid() };
    let n1 = write_chunk(&raw const b"AB"[0], 2);
    let n2 = write_chunk(&raw const b"CD\n"[0], 3);
    let rc = unsafe { core::darwin::close(1) };
    if pid > 0 && n1 == 2 && n2 == 3 && rc == 0 {
        0
    } else if n1 < 0 || n2 < 0 || rc < 0 {
        2
    } else {
        1
    }
}
PROGRAM

cat > "$work/retry_write.rt" <<'PROGRAM'
fn main() -> u8 {
    let msg = b"HELLO\n";
    let mut done = 0usize;
    while done < 6usize {
        let n = unsafe { core::darwin::write(1, &raw const msg[done], 6usize - done) };
        if n < 0isize { return 2; }
        if n == 0isize { return 1; }
        done = done + (n as usize);
    }
    0
}
PROGRAM

mkdir -p "$work/modmain/sub"
cat > "$work/modmain/root.rt" <<'PROGRAM'
// mod ignored;
mod math;
mod sub;
fn main() -> u8 {
    let _msg = b"mod fake;";
    math::combine(sub::seed())
}
PROGRAM
cat > "$work/modmain/math.rt" <<'PROGRAM'
pub fn combine(x: u8) -> u8 { (x << 1) | 1 }
PROGRAM
cat > "$work/modmain/sub/mod.rt" <<'PROGRAM'
pub fn seed() -> u8 { 20u8 }
PROGRAM

mkdir -p "$work/modexp/nested"
cat > "$work/modexp/root.rt" <<'PROGRAM'
// mod nope;
pub mod ops;
mod nested;
#[unsafe(no_mangle)]
pub extern "C" fn mod_entry(x: u32) -> u32 {
    ops::mix(x, nested::bias())
}
#[unsafe(no_mangle)]
pub extern "C" fn nested_export(x: u16) -> u16 {
    nested::twist(x)
}
PROGRAM
cat > "$work/modexp/ops.rt" <<'PROGRAM'
pub fn mix(x: u32, b: u32) -> u32 {
    core::intrinsics::wrapping_add(x ^ b, 3u32)
}
PROGRAM
cat > "$work/modexp/nested/mod.rt" <<'PROGRAM'
pub fn bias() -> u32 { 0x55u32 }
pub fn twist(x: u16) -> u16 {
    core::intrinsics::rotate_left(x ^ 0x1234u16, 5u32)
}
PROGRAM

cat > "$work/export.rt" <<'PROGRAM'
#[unsafe(no_mangle)]
pub extern "C" fn scramble(x: u8) -> u8 {
    let y = x ^ 165u8;
    (y << 3) | (y >> 5)
}
PROGRAM
cat > "$work/nested.rt" <<'PROGRAM'
#[unsafe(no_mangle)]
pub extern "C" fn classify(x: u8) -> u8 {
    if x < 16 { x + 240 } else if x == 128 { 7 } else { x - 16 }
}
PROGRAM
cat > "$work/swap.rt" <<'PROGRAM'
#[unsafe(no_mangle)]
pub extern "C" fn swap(mut x: u8) -> u8 {
    let mut a = x;
    let mut b = 7u8;
    while x != 0 {
        let old = a;
        a = b;
        b = old;
        x = x >> 1;
    }
    a
}
PROGRAM
cat > "$work/breakloop.rt" <<'PROGRAM'
#[unsafe(no_mangle)]
pub extern "C" fn breakloop(mut x: u8) -> u8 {
    loop {
        if x <= 7 { break; }
        x = x >> 1;
        if x > 42 { continue; }
        x = x ^ 1;
    }
    x
}
PROGRAM
cat > "$work/distance.rt" <<'PROGRAM'
#[unsafe(no_mangle)]
pub extern "C" fn distance(a: u32, b: u32) -> u32 { diff(a, b) }
fn addressable(x: u32) -> u32 { let _p = &raw const x; x }
PROGRAM
cat > "$work/chain.rt" <<'PROGRAM'
#[unsafe(no_mangle)]
pub extern "C" fn chain(a: u32, b: u32) -> u32 { nested(a) ^ nested(b) }
fn nested(x: u32) -> u32 { diff(x, 7) & 255 }
PROGRAM
for name in distance chain; do
  echo 'fn diff(a: u32, b: u32) -> u32 { if a < b { b - a } else { a - b } }' >> "$work/$name.rt"
done
cat > "$work/rounds.rt" <<'PROGRAM'
#[unsafe(no_mangle)]
pub extern "C" fn rounds(mut x: u32, key: u32) -> u32 {
    let mut i = 0u32;
    while i < 4 {
        let y = x ^ key;
        x = (y << 5) | (y >> 27);
        i = i + 1;
    }
    x
}
PROGRAM
cat > "$work/word.rt" <<'PROGRAM'
#[unsafe(no_mangle)]
pub extern "C" fn mix(x: u32) -> u32 {
    let y = x ^ 0xdeadbeef;
    (y << 7) | (y >> 25)
}
PROGRAM
cat > "$work/pair.rt" <<'PROGRAM'
#[unsafe(no_mangle)]
pub extern "C" fn mix64(x: u64, key: u64) -> u64 {
    round(round(x, key), x)
}
fn round(x: u64, key: u64) -> u64 {
    let y = x ^ key ^ 0xfedcba9876543210u64;
    (y << 37) | (y >> 27)
}
PROGRAM
cat > "$work/eight.rt" <<'PROGRAM'
#[unsafe(no_mangle)]
pub extern "C" fn pick(a: u64, b: u64, c: u64, d: u64, e: u64, f: u64, g: u64, h: u64) -> u64 {
    (a & b) ^ (c | d) ^ (e & f) ^ (g | h)
}
PROGRAM
cat > "$work/mixed.rt" <<'PROGRAM'
#[unsafe(no_mangle)]
pub extern "C" fn mixed(x: u32, y: u64) -> u64 { y ^ (x as u64) }
PROGRAM

cat > "$work/ffi_all.rt" <<'PROGRAM'
use core::intrinsics::{
    abs, max, min, rotate_left, rotate_right, truncating_cast,
    wrapping_abs, wrapping_add, wrapping_mul, wrapping_shl, wrapping_shr, wrapping_sub,
};
use core::hint::{black_box, select_unpredictable};

#[derive(Copy)]
struct Acc { sum: u32, tag: u8 }

#[derive(Copy)]
enum Step {
    Add(u32),
    Xor(u32),
}

fn apply_step(acc: Acc, step: Step) -> Acc {
    match step {
        Step::Add(v) => Acc { sum: wrapping_add(acc.sum, v), tag: wrapping_add(acc.tag, 1u8) },
        Step::Xor(v) => Acc { sum: acc.sum ^ v, tag: wrapping_add(acc.tag, 2u8) },
    }
}

fn wrap_opt(x: u32) -> Option<u32> {
    if (x & 1u32) == 0u32 { Some(x) } else { None }
}

#[unsafe(no_mangle)]
pub extern "C" fn zero_arg() -> u32 {
    black_box(0x12345678u32)
}

#[unsafe(no_mangle)]
pub extern "C" fn unit_nop(x: u32) {
    let _v = black_box(wrapping_add(x, 1u32));
}

#[unsafe(no_mangle)]
pub extern "C" fn mix8(
    flag: bool, a: u8, b: u16, c: u32, d: i8, e: i16, f: i32, g: i64,
) -> i64 {
    let u = truncating_cast::<u64, i64>(wrapping_add(wrapping_add(a as u64, b as u64), c as u64));
    let s = wrapping_add(wrapping_add(d as i64, e as i64), f as i64);
    select_unpredictable(flag, wrapping_add(u, wrapping_sub(g, s)), wrapping_sub(s, u))
}

#[unsafe(no_mangle)]
pub extern "C" fn ptr_mix(u: usize, s: isize) -> isize {
    let ui = truncating_cast::<usize, isize>(u);
    select_unpredictable(s < 0isize, wrapping_sub(s, ui), wrapping_add(s, ui))
}

#[unsafe(no_mangle)]
pub extern "C" fn signed_div_rem(a: i32, b: i32) -> i32 {
    if b == 0i32 || (a == -2147483648i32 && b == -1i32) {
        0i32
    } else {
        wrapping_add(a / b, a % b)
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn signed_cmp_shift(a: i32, b: i32) -> i32 {
    let wa = wrapping_abs(a);
    let aa = if a == -2147483648i32 { 0i32 } else { wrapping_sub(abs(a), -a) };
    let lo = min(a, b);
    let hi = max(a, b);
    let cmp_bits =
        ((a < b) as i32)
        | (((a <= b) as i32) << 1u32)
        | (((a > b) as i32) << 2u32)
        | (((a >= b) as i32) << 3u32);
    let sh = wrapping_add(wrapping_shr(a, 2u32), wrapping_shl(b, 1u32));
    let t = wrapping_add(wrapping_add(wa, aa), wrapping_add(lo, hi));
    let t2 = wrapping_add(sh, !b);
    wrapping_add(wrapping_add(t, t2), wrapping_mul(cmp_bits, 17i32))
}

#[unsafe(no_mangle)]
pub extern "C" fn signed_narrow(a: i8, b: i16, c: i64) -> i64 {
    let qa = if a == -128i8 { wrapping_abs(a) } else { abs(a) };
    let qb = if b == -32768i16 { wrapping_abs(b) } else { abs(b) };
    let s1 = wrapping_add(a as i16, b);
    let s2 = wrapping_mul(qa as i16, qb);
    let s3 = wrapping_add(c, wrapping_shr(s1 as i64, 1u32));
    let lo = min(s3, s2 as i64);
    let hi = max(s3, s2 as i64);
    wrapping_add(lo, wrapping_sub(hi, wrapping_shl(a as i64, 3u32)))
}

#[unsafe(no_mangle)]
pub extern "C" fn rot_wrap(x8: u8, x16: u16, x32: u32, x64: u64, s: u32) -> u64 {
    let r8 = rotate_left(x8, s) ^ rotate_right(x8, s);
    let r16 = rotate_left(x16, s) ^ rotate_right(x16, s);
    let r32 = rotate_left(x32, s) ^ rotate_right(x32, s);
    let r64 = rotate_left(x64, s) ^ rotate_right(x64, s);
    let t16 = truncating_cast::<u64, u16>(r64);
    let t8 = truncating_cast::<u32, u8>(r32);
    let u = wrapping_add(wrapping_add(r8 as u64, r16 as u64), wrapping_add(r32 as u64, r64));
    wrapping_add(u, wrapping_mul(t16 as u64, t8 as u64))
}

#[unsafe(no_mangle)]
pub extern "C" fn agg_loop(n: u8, seed: u32) -> u32 {
    let mut acc = Acc { sum: seed, tag: n };
    let mut opt = wrap_opt(seed);
    let mut i = 0u32;
    while i < 4u32 {
        let step = if (i & 1u32) == 0u32 {
            Step::Add(wrapping_add(i, acc.tag as u32))
        } else {
            Step::Xor(rotate_left(acc.sum, 3u32))
        };
        acc = apply_step(acc, step);
        opt = match opt {
            Some(v) => Some(wrapping_add(v, acc.sum)),
            None => wrap_opt(acc.sum),
        };
        i = i + 1u32;
    }
    match opt {
        Some(v) => wrapping_add(acc.sum, v),
        None => acc.sum ^ (acc.tag as u32),
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn byte_loop(mut x: u8) -> u8 {
    let mut acc = 0u8;
    while x != 0u8 {
        acc = wrapping_add(acc, 1u8);
        x = x >> 1u32;
    }
    acc
}

#[unsafe(no_mangle)]
pub extern "C" fn sbyte_loop(mut x: i8) -> i8 {
    let mut acc = 0i8;
    while x != 0i8 {
        acc = wrapping_add(acc, if x < 0i8 { -1i8 } else { 1i8 });
        x = x / 2i8;
    }
    acc
}
PROGRAM

cat > "$work/ffi.h" <<'HEADER'
#ifndef RATTLE_FFI_H
#define RATTLE_FFI_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
uint32_t zero_arg(void);
void unit_nop(uint32_t x);
int64_t mix8(bool flag, uint8_t a, uint16_t b, uint32_t c, int8_t d, int16_t e, int32_t f, int64_t g);
ptrdiff_t ptr_mix(size_t u, ptrdiff_t s);
int32_t signed_div_rem(int32_t a, int32_t b);
int32_t signed_cmp_shift(int32_t a, int32_t b);
int64_t signed_narrow(int8_t a, int16_t b, int64_t c);
uint64_t rot_wrap(uint8_t x8, uint16_t x16, uint32_t x32, uint64_t x64, uint32_t s);
uint32_t agg_loop(uint8_t n, uint32_t seed);
uint8_t byte_loop(uint8_t x);
int8_t sbyte_loop(int8_t x);
uint32_t mod_entry(uint32_t x);
uint16_t nested_export(uint16_t x);
#endif
HEADER

cat > "$work/caller.c" <<'CALLER'
#include "ffi.h"
#include <stdint.h>
#include <limits.h>
extern uint8_t scramble(uint8_t);
extern uint8_t classify(uint8_t);
extern uint8_t swap(uint8_t);
extern uint8_t breakloop(uint8_t);
extern uint32_t distance(uint32_t, uint32_t);
extern uint32_t chain(uint32_t, uint32_t);
extern uint32_t rounds(uint32_t, uint32_t);
extern uint32_t mix(uint32_t);
extern uint64_t mix64(uint64_t, uint64_t);
extern uint64_t pick(uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t);
extern uint64_t mixed(uint32_t, uint64_t);

static uint64_t dirty_byte_loop(uint8_t x) {
    uint64_t in = UINT64_C(0xdeadbeef00000000) | (uint32_t)x;
    uint64_t out;
    __asm__ volatile(
        "mov x0, %1\n\t"
        "bl _byte_loop\n\t"
        "mov %0, x0"
        : "=r"(out)
        : "r"(in)
        : "x0", "x1", "x2", "x3", "x4", "x5", "x6", "x7",
          "x8", "x9", "x10", "x11", "x12", "x13", "x14", "x15",
          "x16", "x17", "x30", "cc", "memory");
    return out;
}

static uint64_t dirty_sbyte_loop(int8_t x) {
    uint64_t in = UINT64_C(0xdeadbeef00000000) | (uint32_t)(int32_t)x;
    uint64_t out;
    __asm__ volatile(
        "mov x0, %1\n\t"
        "bl _sbyte_loop\n\t"
        "mov %0, x0"
        : "=r"(out)
        : "r"(in)
        : "x0", "x1", "x2", "x3", "x4", "x5", "x6", "x7",
          "x8", "x9", "x10", "x11", "x12", "x13", "x14", "x15",
          "x16", "x17", "x30", "cc", "memory");
    return out;
}

static uint32_t rotl32(uint32_t x, uint32_t s) { s &= 31; return s ? (x << s) | (x >> (32 - s)) : x; }
static uint32_t rotr32(uint32_t x, uint32_t s) { s &= 31; return s ? (x >> s) | (x << (32 - s)) : x; }
static uint64_t rotl64(uint64_t x, uint32_t s) { s &= 63; return s ? (x << s) | (x >> (64 - s)) : x; }
static uint64_t rotr64(uint64_t x, uint32_t s) { s &= 63; return s ? (x >> s) | (x << (64 - s)) : x; }
static uint16_t rotl16(uint16_t x, uint32_t s) { s &= 15; return (uint16_t)(s ? ((x << s) | (x >> (16 - s))) : x); }
static uint16_t rotr16(uint16_t x, uint32_t s) { s &= 15; return (uint16_t)(s ? ((x >> s) | (x << (16 - s))) : x); }
static uint8_t rotl8(uint8_t x, uint32_t s) { s &= 7; return (uint8_t)(s ? ((x << s) | (x >> (8 - s))) : x); }
static uint8_t rotr8(uint8_t x, uint32_t s) { s &= 7; return (uint8_t)(s ? ((x >> s) | (x << (8 - s))) : x); }

static int32_t ref_signed_div_rem(int32_t a, int32_t b) {
    if (b == 0 || (a == INT32_MIN && b == -1)) return 0;
    return (int32_t)((uint32_t)(a / b) + (uint32_t)(a % b));
}

static int32_t ref_signed_cmp_shift(int32_t a, int32_t b) {
    uint32_t wa = a < 0 ? (uint32_t)0 - (uint32_t)a : (uint32_t)a;
    uint32_t aa = a == INT32_MIN ? 0u : (wa - ((uint32_t)0 - (uint32_t)a));
    int32_t lo = a < b ? a : b;
    int32_t hi = a > b ? a : b;
    int32_t cmp_bits = (a < b ? 1 : 0) | (a <= b ? 2 : 0) | (a > b ? 4 : 0) | (a >= b ? 8 : 0);
    uint32_t sh = ((uint32_t)(a >> 2)) + ((uint32_t)b << 1);
    uint32_t t = wa + aa + (uint32_t)lo + (uint32_t)hi;
    uint32_t t2 = sh + (uint32_t)(~b);
    return (int32_t)(t + t2 + (uint32_t)(cmp_bits * 17));
}

static int64_t ref_signed_narrow(int8_t a, int16_t b, int64_t c) {
    uint8_t qa = a < 0 ? (uint8_t)(0u - (uint8_t)a) : (uint8_t)a;
    uint16_t qb = b < 0 ? (uint16_t)(0u - (uint16_t)b) : (uint16_t)b;
    int16_t s1 = (int16_t)((uint16_t)(int16_t)a + (uint16_t)b);
    int16_t s2 = (int16_t)((uint16_t)(int8_t)qa * (uint16_t)qb);
    int64_t s3 = (int64_t)((uint64_t)c + (uint64_t)((int64_t)s1 >> 1));
    int64_t lo = s3 < (int64_t)s2 ? s3 : (int64_t)s2;
    int64_t hi = s3 > (int64_t)s2 ? s3 : (int64_t)s2;
    return (int64_t)((uint64_t)lo + ((uint64_t)hi - ((uint64_t)(int64_t)a << 3)));
}

static uint32_t ref_agg_loop(uint8_t n, uint32_t seed) {
    uint32_t sum = seed;
    uint8_t tag = n;
    int has = (seed & 1u) == 0u;
    uint32_t opt = seed;
    for (uint32_t i = 0; i < 4; ++i) {
        if ((i & 1u) == 0u) {
            sum += i + tag;
            tag = (uint8_t)(tag + 1u);
        } else {
            sum ^= rotl32(sum, 3u);
            tag = (uint8_t)(tag + 2u);
        }
        if (has) {
            opt += sum;
        } else {
            has = (sum & 1u) == 0u;
            opt = sum;
        }
    }
    return has ? (sum + opt) : (sum ^ tag);
}

int main(void) {
    if (zero_arg() != 0x12345678u) return 11;
    unit_nop(42u);
    for (unsigned x = 0; x < 256; ++x) {
        unsigned y = x ^ 165;
        if (scramble((uint8_t)x) != (uint8_t)((y << 3) | (y >> 5))) return 1;
        if (classify((uint8_t)x) != (x < 16 ? x + 240 : x == 128 ? 7 : x - 16)) return 5;
        unsigned bits = 0;
        for (unsigned n = x; n; n >>= 1) ++bits;
        if (swap((uint8_t)x) != (bits & 1 ? 7 : x)) return 8;
        unsigned n = x;
        while (n > 7) {
            n >>= 1;
            if (n <= 42) n ^= 1;
        }
        if (breakloop((uint8_t)x) != n) return 9;
        if ((uint32_t)dirty_byte_loop((uint8_t)x) != (uint32_t)bits) return 12;
        int8_t sx = (int8_t)x;
        int8_t sacc = 0;
        int8_t sv = sx;
        while (sv != 0) {
            sacc = (int8_t)(sacc + (sv < 0 ? -1 : 1));
            sv = (int8_t)(sv / 2);
        }
        if ((int32_t)(uint32_t)dirty_sbyte_loop(sx) != (int32_t)sacc) return 13;
    }
    if (distance(0, UINT32_MAX) != UINT32_MAX || distance(UINT32_MAX, 0) != UINT32_MAX ||
        distance(UINT32_MAX, UINT32_MAX) != 0) return 6;
    if (signed_div_rem(INT32_MIN, -1) != ref_signed_div_rem(INT32_MIN, -1)) return 14;
    if (signed_div_rem(INT32_MIN, 0) != ref_signed_div_rem(INT32_MIN, 0)) return 14;
    if (signed_div_rem(-1234567, -37) != ref_signed_div_rem(-1234567, -37)) return 14;
    if (signed_cmp_shift(INT32_MIN, -1) != ref_signed_cmp_shift(INT32_MIN, -1)) return 23;
    if (signed_cmp_shift(-1234567, -37) != ref_signed_cmp_shift(-1234567, -37)) return 23;
    if (signed_narrow(-128, -32768, INT64_MIN) != ref_signed_narrow(-128, -32768, INT64_MIN)) return 15;
    if (signed_narrow(-5, -300, -1000000) != ref_signed_narrow(-5, -300, -1000000)) return 15;
    for (uint32_t i = 0; i < 65536; ++i) {
        uint32_t x = i == 65535 ? UINT32_MAX : i * 0x9e3779b1u;
        uint32_t y = x ^ 0xdeadbeef;
        if (distance(x, y) != (x < y ? y - x : x - y)) return 6;
        uint32_t dx = x < 7 ? 7 - x : x - 7, dy = y < 7 ? 7 - y : y - 7;
        if (chain(x, y) != ((dx ^ dy) & 255)) return 7;
        uint32_t r = x;
        for (unsigned k = 0; k < 4; ++k) {
            uint32_t t = r ^ y;
            r = (t << 5) | (t >> 27);
        }
        if (rounds(x, y) != r) return 10;
        if (mix(x) != ((y << 7) | (y >> 25))) return 2;
        uint64_t a = ((uint64_t)y << 32) | x;
        uint64_t b = i * UINT64_C(0x9e3779b97f4a7c15);
        uint64_t z = a ^ b ^ UINT64_C(0xfedcba9876543210);
        z = ((z << 37) | (z >> 27)) ^ a ^ UINT64_C(0xfedcba9876543210);
        if (mix64(a, b) != ((z << 37) | (z >> 27))) return 3;
        uint64_t c = a ^ (b >> 13), d = a + b, e = d * 17, f = a - b, g = ~b, h = b << 33;
        if (pick(a,b,c,d,e,f,g,h) != ((a & b) ^ (c | d) ^ (e & f) ^ (g | h))) return 4;
        if (mixed(x, a) != (a ^ x)) return 16;
        bool flag = (i & 1u) != 0u;
        uint8_t u8 = (uint8_t)x;
        uint16_t u16 = (uint16_t)y;
        int8_t s8 = (int8_t)u8;
        int16_t s16 = (int16_t)u16;
        int32_t s32 = (int32_t)x;
        int64_t s64 = (int64_t)a;
        uint64_t u_sum = (uint64_t)u8 + (uint64_t)u16 + (uint64_t)x;
        int64_t s_sum = (int64_t)s8 + (int64_t)s16 + (int64_t)s32;
        int64_t want8 = flag
            ? (int64_t)(u_sum + ((uint64_t)s64 - (uint64_t)s_sum))
            : (int64_t)((uint64_t)s_sum - u_sum);
        if (mix8(flag, u8, u16, x, s8, s16, s32, s64) != want8) return 17;
        ptrdiff_t wantp = s64 < 0
            ? (ptrdiff_t)((uint64_t)s64 - (uint64_t)b)
            : (ptrdiff_t)((uint64_t)s64 + (uint64_t)b);
        if (ptr_mix((size_t)b, (ptrdiff_t)s64) != wantp) return 18;
        if (signed_div_rem((int32_t)x, (int32_t)y) != ref_signed_div_rem((int32_t)x, (int32_t)y)) return 14;
        if (signed_cmp_shift((int32_t)x, (int32_t)y) != ref_signed_cmp_shift((int32_t)x, (int32_t)y)) return 23;
        if (signed_narrow(s8, s16, s64) != ref_signed_narrow(s8, s16, s64)) return 15;
        uint8_t r8 = rotl8(u8, i) ^ rotr8(u8, i);
        uint16_t r16 = rotl16(u16, i) ^ rotr16(u16, i);
        uint32_t r32 = rotl32(x, i) ^ rotr32(x, i);
        uint64_t r64 = rotl64(a, i) ^ rotr64(a, i);
        uint64_t wantr = (uint64_t)r8 + (uint64_t)r16 + (uint64_t)r32 + r64 +
            (uint64_t)(uint16_t)r64 * (uint64_t)(uint8_t)r32;
        if (rot_wrap(u8, u16, x, a, i) != wantr) return 19;
        if (agg_loop(u8, x) != ref_agg_loop(u8, x)) return 20;
        if (mod_entry(x) != ((x ^ 0x55u) + 3u)) return 21;
        if (nested_export(u16) != rotl16((uint16_t)(u16 ^ 0x1234u), 5u)) return 22;
    }
    return 0;
}
CALLER

cat > "$work/caller.swift" <<'SWIFT'
import Darwin
let z = zero_arg()
if z != 0x12345678 { exit(1) }
unit_nop(z)
let m = mix8(true, 10, 200, 3000, -5, -100, -1000, 1_000_000)
let wantM = Int64(10 + 200 + 3000) &+ (1_000_000 &- Int64(-5 + -100 + -1000))
if m != wantM { exit(2) }
if ptr_mix(9, -4) != -13 { exit(3) }
if ptr_mix(9, 4) != 13 { exit(4) }
if byte_loop(0xff) != 8 { exit(5) }
if sbyte_loop(-128) != -8 { exit(6) }
if sbyte_loop(127) != 7 { exit(7) }
if mod_entry(0xaa) != ((0xaa ^ 0x55) + 3) { exit(8) }
if nested_export(0x1234) != 0 { exit(9) }
_ = signed_div_rem(-77, 13)
_ = signed_cmp_shift(-77, 13)
_ = signed_narrow(-12, -300, -5000)
_ = rot_wrap(0xab, 0xcdef, 0x12345678, 0xfedcba9876543210, 5)
_ = agg_loop(7, 42)
exit(0)
SWIFT

for destination in macos ios ios-simulator; do
  case "$destination" in
    macos) sdk=macosx; swift_target=arm64-apple-macos13.0 ;;
    ios) sdk=iphoneos; swift_target=arm64-apple-ios16.0 ;;
    ios-simulator) sdk=iphonesimulator; swift_target=arm64-apple-ios16.0-simulator ;;
  esac
  ./build.sh "$destination" "$work/main.rt" "$work/$destination"
  for name in pid write rich_main multicall retry_write; do
    ./build.sh "$destination" "$work/$name.rt" "$work/$destination-$name"
  done
  ./build.sh "$destination" "$work/modmain/root.rt" "$work/$destination-modmain"
  objects=()
  for name in export word pair eight nested distance chain swap breakloop rounds mixed ffi_all; do
    file="$work/$destination-$name.o"
    ./build.sh --object "$destination" "$work/$name.rt" "$file"
    objects+=("$file")
  done
  modexp_obj="$work/$destination-modexp.o"
  ./build.sh --object "$destination" "$work/modexp/root.rt" "$modexp_obj"
  objects+=("$modexp_obj")
  xcrun --sdk "$sdk" clang -arch arm64 -Wall -Wextra -Werror -O2 \
    "$work/caller.c" "${objects[@]}" -o "$work/$destination-caller"
  xcrun --sdk "$sdk" swiftc -target "$swift_target" -import-objc-header "$work/ffi.h" \
    "$work/caller.swift" "$work/$destination-ffi_all.o" "$modexp_obj" \
    -o "$work/$destination-swift-caller"
  for name in pair distance chain swap rounds mixed ffi_all; do
    ./build.sh --verify --linked "$destination" "$work/$name.rt" "$work/$destination-caller"
  done
  ./build.sh --verify --linked "$destination" "$work/modexp/root.rt" "$work/$destination-caller"
  ./build.sh --verify --linked "$destination" "$work/ffi_all.rt" "$work/$destination-swift-caller"
  ./build.sh --verify --linked "$destination" "$work/modexp/root.rt" "$work/$destination-swift-caller"
done

expect_exit() {
  local expected=$1 result=0
  shift
  "$@" || result=$?
  if [ "$result" != "$expected" ]; then
    echo "expected $expected, got $result from $*" >&2
    exit 1
  fi
}
expect_exit 42 "$work/macos"
expect_exit 42 xcrun simctl spawn -s "$sim_udid" "$work/ios-simulator"
expect_exit 41 "$work/macos-modmain"
expect_exit 41 xcrun simctl spawn -s "$sim_udid" "$work/ios-simulator-modmain"
expect_exit 0 "$work/macos-caller"
expect_exit 0 xcrun simctl spawn -s "$sim_udid" "$work/ios-simulator-caller"
expect_exit 0 "$work/macos-swift-caller"
expect_exit 0 xcrun simctl spawn -s "$sim_udid" "$work/ios-simulator-swift-caller"

# Expected rich_main exit: (acc=24, sz=8, al=4) -> 36.
expect_exit 36 "$work/macos-rich_main"
expect_exit 36 xcrun simctl spawn -s "$sim_udid" "$work/ios-simulator-rich_main"

printf 'OK\n' > "$work/expected"
expect_exit 0 "$work/macos-write" > "$work/output"
cmp "$work/expected" "$work/output"
expect_exit 0 xcrun simctl spawn -s "$sim_udid" "$work/ios-simulator-write" > "$work/output"
cmp "$work/expected" "$work/output"
expect_exit 2 "$work/macos-write" >&-
# Leave one byte below Bash's 1 KiB file limit on the same descriptor.
(
  ulimit -f 1
  dd if=/dev/zero bs=1023 count=1 2>/dev/null
  expect_exit 1 "$work/macos-write"
) > "$work/limited"
test "$(wc -c < "$work/limited")" -eq 1024
test "$(tail -c 1 "$work/limited")" = O

printf 'ABCD\n' > "$work/expected_mc"
expect_exit 0 "$work/macos-multicall" > "$work/output"
cmp "$work/expected_mc" "$work/output"
expect_exit 0 xcrun simctl spawn -s "$sim_udid" "$work/ios-simulator-multicall" > "$work/output"
cmp "$work/expected_mc" "$work/output"

printf 'HELLO\n' > "$work/expected_hello"
expect_exit 0 "$work/macos-retry_write" > "$work/output"
cmp "$work/expected_hello" "$work/output"
expect_exit 0 xcrun simctl spawn -s "$sim_udid" "$work/ios-simulator-retry_write" > "$work/output"
cmp "$work/expected_hello" "$work/output"
expect_exit 2 "$work/macos-retry_write" >&-
(
  trap '' XFSZ
  ulimit -f 1
  dd if=/dev/zero bs=1022 count=1 2>/dev/null
  expect_exit 2 "$work/macos-retry_write"
) > "$work/limited_retry"
test "$(wc -c < "$work/limited_retry")" -eq 1024
test "$(tail -c 2 "$work/limited_retry")" = HE

expect_pid() {
  local pid=$1
  expect_exit "$((pid > 7 ? ((pid ^ 7) & 255) : 0))" wait "${2:-$pid}"
}
"$work/macos-pid" &
expect_pid "$!"

# simctl has its own PID. Stop its child at launch to read the simulated PID.
xcrun simctl spawn -s -w "$sim_udid" "$work/ios-simulator-pid" &
runner=$!
pid=
for ((attempt=0; attempt<50; attempt++)); do
  pid=$(ps -axo pid=,ppid=,stat=,comm= |
    awk -v parent="$runner" '$2 == parent && $3 ~ /^T/ && /ios-simulator-pid$/ { print $1 }')
  if [ -n "$pid" ]; then break; fi
  sleep 0.1
done
if [[ ! "$pid" =~ ^[0-9]+$ ]]; then
  echo 'could not identify the suspended simulator process' >&2
  exit 1
fi
kill -CONT "$pid"
expect_pid "$pid" "$runner"
runner=

# A successful check with the same inputs distinguishes rejection from a broken verifier.
./build.sh --verify macos "$work/main.rt" "$work/macos"
for name in pid write rich_main multicall retry_write; do
  ./build.sh --verify macos "$work/$name.rt" "$work/macos-$name"
done
echo 'fn main() -> u8 { 255 }' > "$work/other.rt"
./build.sh macos "$work/other.rt" "$work/other"
expect_exit 255 "$work/other"

reject() {
  local reason=$1
  shift
  if ./build.sh "$@" > "$work/log" 2>&1 || ! grep -Fq "$reason" "$work/log"; then
    echo "expected rejection for '$reason' from $*" >&2
    cat "$work/log" >&2
    exit 1
  fi
}

reject 'TypeMismatch: in' --verify macos "$work/main.rt" "$work/other"
reject 'TypeMismatch: in' --verify ios "$work/main.rt" "$work/ios-simulator"
sed 's/OK/NO/' "$work/write.rt" > "$work/other.rt"
reject 'TypeMismatch: in' --verify macos "$work/other.rt" "$work/macos-write"
sed 's/else { 1 }/else { 3 }/' "$work/write.rt" > "$work/other.rt"
reject 'TypeMismatch: in' --verify macos "$work/other.rt" "$work/macos-write"
# Change only the import name, keeping the call and result instructions intact.
LC_ALL=C sed 's/_getpid/_getuid/g' "$work/macos-pid" > "$work/wrong-import"
test "$(wc -c < "$work/macos-pid")" -eq "$(wc -c < "$work/wrong-import")"
reject 'TypeMismatch: in' --verify macos "$work/pid.rt" "$work/wrong-import"
# Redirect LDR X16, [X16] to the adjacent slot at [X16, #8].
LC_ALL=C sed "s/$(printf '\x10\x02\x40\xf9')/$(printf '\x10\x06\x40\xf9')/g" \
  "$work/macos-pid" > "$work/wrong-pointer"
reject 'TypeMismatch: in' --verify macos "$work/pid.rt" "$work/wrong-pointer"
# Flip MOV X29, SP (0x910003fd) -> NOP (0xd503201f) in the framed main prologue.
frame_off=$(od -An -v -tx4 "$work/macos-write" | awk '
  { for (i = 1; i <= NF; i++) { if (!found && $i == "910003fd") { print n * 4; found = 1 } n++ } }
')
test -n "$frame_off"
cp "$work/macos-write" "$work/tampered-frame"
printf '\x1f\x20\x03\xd5' | dd of="$work/tampered-frame" bs=1 seek="$frame_off" count=4 conv=notrunc 2>/dev/null
test "$(wc -c < "$work/macos-write")" -eq "$(wc -c < "$work/tampered-frame")"
cmp -s "$work/macos-write" "$work/tampered-frame" && exit 1
reject 'TypeMismatch: in' --verify macos "$work/write.rt" "$work/tampered-frame"
reject 'TypeMismatch: in' --verify ios "$work/pid.rt" "$work/ios-simulator-pid"
sed 's/pid ^ 7/pid ^ 8/' "$work/pid.rt" > "$work/other.rt"
reject 'NoProofFound: in' --verify macos "$work/other.rt" "$work/macos-pid"
echo 'fn main() -> u8 { unsafe { core::darwin::getpid() as u8 } }' > "$work/other.rt"
reject 'the goal fails, at' macos "$work/other.rt" "$work/refused"
grep -Fq '256' "$work/log"
dd if="$work/macos" of="$work/short" bs=1 count=4096 2>/dev/null
reject 'TypeMismatch: in' --verify macos "$work/main.rt" "$work/short"
echo '#![targets("aarch64-ios")] fn main() -> u8 { 42 }' > "$work/other.rt"
./build.sh ios "$work/other.rt" "$work/ios-target"
./build.sh --verify ios "$work/other.rt" "$work/ios-target"
reject 'the crate excludes this target' macos "$work/other.rt" "$work/refused"
echo '#![targets("x86_64-linux")] fn main() -> u8 { 42 }' > "$work/other.rt"
reject 'the crate excludes this target' ios "$work/other.rt" "$work/refused"
echo '#[targets("aarch64-ios")] fn main() -> u8 { 42 }' > "$work/other.rt"
reject 'targets must be an inner attribute' macos "$work/other.rt" "$work/refused"
echo 'fn main() -> u8 { 255u8 + 1u8 }' > "$work/other.rt"
reject 'TypeMismatch: in' ios "$work/other.rt" "$work/refused"
./build.sh --verify --object macos "$work/export.rt" "$work/macos-export.o"
reject 'TypeMismatch: in' --verify --object ios "$work/export.rt" "$work/ios-simulator-export.o"
sed 's/scramble/other/' "$work/export.rt" > "$work/other.rt"
reject 'TypeMismatch: in' --verify --object macos "$work/other.rt" "$work/macos-export.o"
reject 'TypeMismatch: in' --verify --linked macos "$work/other.rt" "$work/macos-caller"
reject 'TypeMismatch: in' --verify --linked ios "$work/pair.rt" "$work/ios-simulator-caller"
reject 'TypeMismatch: in' --verify --linked macos "$work/pair.rt" "$work/macos-pair.o"
# Same export name, different instructions.
sed 's/0xfedcba9876543210/0x0123456789abcdef/' "$work/pair.rt" > "$work/other.rt"
reject 'TypeMismatch: in' --verify --linked macos "$work/other.rt" "$work/macos-caller"
# Relocatable object with an extra unverified symbol must be rejected by --verify --object.
echo 'int extra_unverified(void) { return 7; }' > "$work/extra.c"
xcrun --sdk macosx clang -arch arm64 -c "$work/extra.c" -o "$work/extra.o"
xcrun --sdk macosx ld -r "$work/macos-export.o" "$work/extra.o" -o "$work/combined.o"
reject 'TypeMismatch: in' --verify --object macos "$work/export.rt" "$work/combined.o"
# Overflow and fault checks.
echo '#[unsafe(no_mangle)] pub extern "C" fn bad(x: u8) -> u8 { x + 1 }' > "$work/other.rt"
reject 'the goal fails, at' --object macos "$work/other.rt" "$work/refused"
cat > "$work/fault.rt" <<'PROGRAM'
#[unsafe(no_mangle)]
pub extern "C" fn bad(x: u8) -> u8 { subtract(x) }
fn subtract(x: u8) -> u8 { if x == 0 { x - 1 } else { x } }
PROGRAM
reject 'the goal fails, at' --object macos "$work/fault.rt" "$work/refused"
echo '#[unsafe(no_mangle)] pub extern "C" fn div_ovf(x: i32, y: i32) -> i32 { x / y }' > "$work/other.rt"
reject 'the goal fails, at' --object macos "$work/other.rt" "$work/refused"
echo '#[unsafe(no_mangle)] pub extern "C" fn div_min(x: i32) -> i32 { x / -1i32 }' > "$work/other.rt"
reject 'the goal fails, where it asks for' --object macos "$work/other.rt" "$work/refused"
grep -Fq '2147483648' "$work/log"
echo '#[unsafe(no_mangle)] pub extern "C" fn bad_div(x: u32, y: u32) -> u32 { x / y }' > "$work/other.rt"
reject 'the goal fails, at' --object macos "$work/other.rt" "$work/refused"
echo '#[unsafe(no_mangle)] pub extern "C" fn bad_cast(x: u64) -> i64 { x as i64 }' > "$work/other.rt"
reject 'the goal fails, at' --object macos "$work/other.rt" "$work/refused"
mkdir -p "$work/subext"
echo 'mod sub; #[unsafe(no_mangle)] pub extern "C" fn ok(x: u32) -> u32 { x }' > "$work/subext/root.rt"
echo '#[unsafe(no_mangle)] pub extern "C" fn bad(x: u32) -> u32 { x }' > "$work/subext/sub.rt"
reject 'an extern function' --object macos "$work/subext/root.rt" "$work/refused"
# A loop that never finishes for zero must fail verification before execution.
sed 's/while x != 0/while x == 0/' "$work/swap.rt" > "$work/other.rt"
reject "other has \`false\` (found)" --object macos "$work/other.rt" "$work/refused"
# A symbolic-bound word loop exceeds the proof unroller and is refused.
echo '#[unsafe(no_mangle)] pub extern "C" fn slow(mut x: u32) -> u32 { while x != 0 { x = x >> 1; } x }' > "$work/other.rt"
reject 'unsupported export slow' --object macos "$work/other.rt" "$work/refused"
# The unused addressable helper above becomes reachable here.
sed 's/diff(a, b)/addressable(a)/' "$work/distance.rt" > "$work/other.rt"
reject 'unsupported export distance' --object macos "$work/other.rt" "$work/refused"
# An unrelated definition must not buy another recursive call.
cat > "$work/other.rt" <<'PROGRAM'
#[unsafe(no_mangle)]
pub extern "C" fn finite(x: u32) -> u32 { helper(x, true) }
fn helper(x: u32, again: bool) -> u32 { if again { helper(x, false) } else { x } }
fn unused() -> u32 { 12 }
PROGRAM
reject 'unsupported export finite' --object macos "$work/other.rt" "$work/refused"
echo '#[unsafe(no_mangle)] pub extern "C" fn bad(x: u32) -> u32 { x + 1 }' > "$work/other.rt"
reject 'the goal fails, at' --object macos "$work/other.rt" "$work/refused"
grep -Fq '4294967295' "$work/log"
echo '#[unsafe(no_mangle)] pub extern "C" fn bad(x: u64) -> u64 { x + 1 }' > "$work/other.rt"
reject 'the goal fails, at' --object macos "$work/other.rt" "$work/refused"
grep -Fq '18446744073709551615' "$work/log"
sed 's/h: u64/h: u64, i: u64/' "$work/eight.rt" > "$work/other.rt"
reject 'expected 0 to 8 integer/bool arguments and a scalar or unit result' --object macos "$work/other.rt" "$work/refused"
echo '#[unsafe(no_mangle)] pub extern "C" fn char_arg(c: char) -> u32 { 0 }' > "$work/other.rt"
reject 'expected 0 to 8 integer/bool arguments and a scalar or unit result' --object macos "$work/other.rt" "$work/refused"
echo '#[unsafe(no_mangle)] pub extern "C" fn char_ret(x: u32) -> char { '\''a'\'' }' > "$work/other.rt"
reject 'expected 0 to 8 integer/bool arguments and a scalar or unit result' --object macos "$work/other.rt" "$work/refused"
mkdir -p "$work/dupexp"
cat > "$work/dupexp/root.rt" <<'PROGRAM'
mod other;
#[unsafe(no_mangle)]
pub extern "C" fn same_sym(x: u32) -> u32 { x }
PROGRAM
echo '#[unsafe(no_mangle)] pub extern "C" fn same_sym(x: u32) -> u32 { x }' > "$work/dupexp/other.rt"
reject 'the reference front end refused' --object macos "$work/dupexp/root.rt" "$work/refused"
echo '#[unsafe(no_mangle)] pub extern "C" fn addr(x: u32) -> u32 { let p = &raw const x; x }' > "$work/other.rt"
reject 'unsupported export addr' --object macos "$work/other.rt" "$work/refused"

# Module discovery rejections in build.sh.
mkdir -p "$work/modmiss" "$work/modamb/both" "$work/modcyc"
echo 'mod missing; fn main() -> u8 { 0 }' > "$work/modmiss/root.rt"
reject 'missing module missing' macos "$work/modmiss/root.rt" "$work/refused"
echo 'mod both; fn main() -> u8 { 0 }' > "$work/modamb/root.rt"
echo 'pub fn x() -> u8 { 0 }' > "$work/modamb/both.rt"
echo 'pub fn x() -> u8 { 0 }' > "$work/modamb/both/mod.rt"
reject 'ambiguous module both' macos "$work/modamb/root.rt" "$work/refused"
echo 'mod a; fn main() -> u8 { 0 }' > "$work/modcyc/root.rt"
ln -s "$work/modcyc/root.rt" "$work/modcyc/a.rt"
reject 'cyclic mod declaration' macos "$work/modcyc/root.rt" "$work/refused"

test ! -e "$work/refused"
echo "APPLE CHECK SUITE PASSED"
