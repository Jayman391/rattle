#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

here=$(cd -- "$(dirname -- "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
prefix=${CROSS_COMPILE-aarch64-linux-gnu-}
cc="${prefix}gcc"
qemu=${QEMU_AARCH64:-qemu-aarch64}
compile="$here/../compile.py"

for name in mixed arithmetic; do
    echo "Testing $name.rt"
    "$compile" "$here/$name.rt" -o "$tmp/$name.o"
    "$cc" -std=c11 -O2 -Wall -Wextra -Werror -static "-DTEST_$name" \
        "$here/runner.c" "$tmp/$name.o" -o "$tmp/$name"
    "$qemu" "$tmp/$name"
done

# Compare .text with an independent assembler for the last argument
# register, a return in place, and a zero with all upper lanes omitted.
check_text() {
    printf '%s\n' "$1" > "$tmp/text.rt"
    "$compile" "$tmp/text.rt" -o "$tmp/actual.o"
    printf '%s\n' "$2" | "${prefix}as" -EL -o "$tmp/expected.o" -
    for obj in actual expected; do
        "${prefix}objcopy" -O binary -j .text "$tmp/$obj.o" "$tmp/$obj.bin"
    done
    cmp "$tmp/expected.bin" "$tmp/actual.bin"
}
check_text 'pub fn pick(a:u64,b:u64,c:u64,d:u64,e:u64,f:u64,g:u64,h:u64)->u64 { h }' 'mov x0, x7; ret'
check_text 'pub fn identity(a: u64) -> u64 { a }' 'ret'
check_text 'pub fn zero() -> u64 { 0u64 }' 'movz x0, 0; ret'
echo "Matched three GNU assembler encodings"

reject() {
    printf '%s\n' "$1" > "$tmp/invalid.rt"
    if "$compile" "$tmp/invalid.rt" -o "$tmp/invalid.o" >"$tmp/log" 2>&1 ||
       [[ -e "$tmp/invalid.o" ]] || ! grep -Fq "$2" "$tmp/log"; then
        cat "$tmp/log" >&2
        echo "Expected rejection containing '$2' for $1" >&2
        exit 1
    fi
}
reject 'pub fn f(a: u32) -> u32 { a }' 'expected zero to eight u64'
reject 'pub fn f(a: u64) -> u64 ensures { result ≡ a } { a }' 'without contracts'
reject 'pub fn f(a: u64, b: u64) -> u64 { a / b }' 'unsupported binary operation'
reject 'pub fn f(a:u64)->u64 { a ^ 1 ^ 2 ^ 3 ^ 4 ^ 5 ^ 6 ^ 7 ^ 8 }' 'out of registers'
echo "Rejected unsupported inputs without emitting objects"
