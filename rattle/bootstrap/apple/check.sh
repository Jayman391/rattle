#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Pass the UDID of an available iOS simulator. No app installation is needed.
set -euo pipefail
: "${1:?usage: check.sh SIMULATOR_UDID}"
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat > "$work/main.rt" <<'PROGRAM'
fn twice(n: u8) -> u8 { n + n }
fn main() -> u8 { twice(21) }
PROGRAM

cat > "$work/export.rt" <<'PROGRAM'
#[unsafe(no_mangle)]
pub extern "C" fn scramble(x: u8) -> u8 {
    let y = x ^ 165u8;
    (y << 3) | (y >> 5)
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
cat > "$work/caller.c" <<'CALLER'
#include <stdint.h>
extern uint8_t scramble(uint8_t);
extern uint32_t mix(uint32_t);
extern uint64_t mix64(uint64_t, uint64_t);
extern uint64_t pick(uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t);
int main(void) {
    for (unsigned x = 0; x < 256; ++x) {
        unsigned y = x ^ 165;
        if (scramble(x) != (uint8_t)((y << 3) | (y >> 5))) return 1;
    }
    for (uint32_t i = 0; i < 65536; ++i) {
        uint32_t x = i == 65535 ? UINT32_MAX : i * 0x9e3779b1u;
        uint32_t y = x ^ 0xdeadbeef;
        if (mix(x) != ((y << 7) | (y >> 25))) return 2;
        uint64_t a = ((uint64_t)y << 32) | x;
        uint64_t b = i * UINT64_C(0x9e3779b97f4a7c15);
        uint64_t z = a ^ b ^ UINT64_C(0xfedcba9876543210);
        if (mix64(a, b) != ((z << 37) | (z >> 27))) return 3;
        uint64_t c = a ^ (b >> 13), d = a + b, e = d * 17, f = a - b, g = ~b, h = b << 33;
        if (pick(a,b,c,d,e,f,g,h) != ((a & b) ^ (c | d) ^ (e & f) ^ (g | h))) return 4;
    }
    return 0;
}
CALLER

for destination in macos ios ios-simulator; do
  case "$destination" in
    macos) sdk=macosx ;;
    ios) sdk=iphoneos ;;
    ios-simulator) sdk=iphonesimulator ;;
  esac
  ./build.sh "$destination" "$work/main.rt" "$work/$destination"
  objects=()
  for name in export word pair eight; do
    file="$work/$destination-$name.o"
    ./build.sh --object "$destination" "$work/$name.rt" "$file"
    objects+=("$file")
  done
  xcrun --sdk "$sdk" clang -arch arm64 -Wall -Wextra -Werror -O2 \
    "$work/caller.c" "${objects[@]}" -o "$work/$destination-caller"
  ./build.sh --verify --linked "$destination" "$work/pair.rt" "$work/$destination-caller"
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
expect_exit 42 xcrun simctl spawn -s "$1" "$work/ios-simulator"
expect_exit 0 "$work/macos-caller"
expect_exit 0 xcrun simctl spawn -s "$1" "$work/ios-simulator-caller"

# A successful check with the same inputs distinguishes rejection from a broken verifier.
./build.sh --verify macos "$work/main.rt" "$work/macos"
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
dd if="$work/macos" of="$work/short" bs=1 count=4096 2>/dev/null
reject 'TypeMismatch: in' --verify macos "$work/main.rt" "$work/short"
echo '#![targets("aarch64-ios")] fn main() -> u8 { 42 }' > "$work/other.rt"
./build.sh --verify ios "$work/other.rt" "$work/ios"
reject 'the crate excludes this target' macos "$work/other.rt" "$work/refused"
echo '#![targets("x86_64-linux")] fn main() -> u8 { 42 }' > "$work/other.rt"
reject 'the crate excludes this target' ios "$work/other.rt" "$work/refused"
echo '#[targets("aarch64-ios")] fn main() -> u8 { 42 }' > "$work/other.rt"
reject 'targets must be an inner attribute' macos "$work/other.rt" "$work/refused"
echo 'fn main() -> u8 { 255u8 + 1u8 }' > "$work/other.rt"
reject 'got std.Option.none' ios "$work/other.rt" "$work/refused"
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
# One fault at 255 is enough to reject the whole export.
echo '#[unsafe(no_mangle)] pub extern "C" fn bad(x: u8) -> u8 { x + 1 }' > "$work/other.rt"
reject 'false ≡ true' --object macos "$work/other.rt" "$work/refused"
echo '#[unsafe(no_mangle)] pub extern "C" fn bad(x: u32) -> u32 { x + 1 }' > "$work/other.rt"
reject 'the goal fails, at' --object macos "$work/other.rt" "$work/refused"
grep -Fq '4294967295' "$work/log"
echo '#[unsafe(no_mangle)] pub extern "C" fn bad(x: u64) -> u64 { x + 1 }' > "$work/other.rt"
reject 'the goal fails, at' --object macos "$work/other.rt" "$work/refused"
grep -Fq '18446744073709551615' "$work/log"
sed 's/h: u64/h: u64, i: u64/' "$work/eight.rt" > "$work/other.rt"
reject '1 to 8 u32 or u64 arguments' --object macos "$work/other.rt" "$work/refused"
echo '#[unsafe(no_mangle)] pub extern "C" fn mixed(x: u32, y: u64) -> u64 { y }' > "$work/other.rt"
reject 'matching the result' --object macos "$work/other.rt" "$work/refused"
echo '#[unsafe(no_mangle)] pub extern "C" fn addr(x: u32) -> u32 { let p = &raw const x; x }' > "$work/other.rt"
reject 'an export needs addressable storage' --object macos "$work/other.rt" "$work/refused"
test ! -e "$work/refused"
