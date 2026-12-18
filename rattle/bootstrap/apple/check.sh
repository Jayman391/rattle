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
cat > "$work/caller.c" <<'CALLER'
#include <stdint.h>
extern uint8_t scramble(uint8_t);
extern uint32_t mix(uint32_t);
int main(void) {
    for (unsigned x = 0; x < 256; ++x) {
        unsigned y = x ^ 165;
        if (scramble(x) != (uint8_t)((y << 3) | (y >> 5))) return 1;
    }
    for (uint32_t i = 0; i < 65536; ++i) {
        uint32_t x = i == 65535 ? UINT32_MAX : i * 0x9e3779b1u;
        uint32_t y = x ^ 0xdeadbeef;
        if (mix(x) != ((y << 7) | (y >> 25))) return 2;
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
  ./build.sh --object "$destination" "$work/export.rt" "$work/$destination.o"
  ./build.sh --object "$destination" "$work/word.rt" "$work/$destination-word.o"
  xcrun --sdk "$sdk" clang -arch arm64 -Wall -Wextra -Werror -O2 \
    "$work/caller.c" "$work/$destination.o" "$work/$destination-word.o" -o "$work/$destination-caller"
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
./build.sh --verify --object macos "$work/export.rt" "$work/macos.o"
reject 'TypeMismatch: in' --verify --object ios "$work/export.rt" "$work/ios-simulator.o"
sed 's/scramble/other/' "$work/export.rt" > "$work/other.rt"
reject 'TypeMismatch: in' --verify --object macos "$work/other.rt" "$work/macos.o"
# One fault at 255 is enough to reject the whole export.
echo '#[unsafe(no_mangle)] pub extern "C" fn bad(x: u8) -> u8 { x + 1 }' > "$work/other.rt"
reject 'false ≡ true' --object macos "$work/other.rt" "$work/refused"
echo '#[unsafe(no_mangle)] pub extern "C" fn bad(x: u32) -> u32 { x + 1 }' > "$work/other.rt"
reject 'the goal fails, at' --object macos "$work/other.rt" "$work/refused"
grep -Fq '4294967295' "$work/log"
echo '#[unsafe(no_mangle)] pub extern "C" fn wide(x: u64) -> u64 { x }' > "$work/other.rt"
reject 'expected a fn(u8) -> u8 or fn(u32) -> u32 export' --object macos "$work/other.rt" "$work/refused"
echo '#[unsafe(no_mangle)] pub extern "C" fn addr(x: u32) -> u32 { let p = &raw const x; x }' > "$work/other.rt"
reject 'an export needs addressable storage' --object macos "$work/other.rt" "$work/refused"
test ! -e "$work/refused"
