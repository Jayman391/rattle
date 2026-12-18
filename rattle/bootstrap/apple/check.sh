#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Pass the UDID of an available iOS simulator. No app installation is needed.
set -euo pipefail
: "${1:?usage: check.sh SIMULATOR_UDID}"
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
cat > "$work/caller.c" <<'CALLER'
#include <stdint.h>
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
int main(void) {
    for (unsigned x = 0; x < 256; ++x) {
        unsigned y = x ^ 165;
        if (scramble(x) != (uint8_t)((y << 3) | (y >> 5))) return 1;
        if (classify(x) != (x < 16 ? x + 240 : x == 128 ? 7 : x - 16)) return 5;
        unsigned bits = 0;
        for (unsigned n = x; n; n >>= 1) ++bits;
        if (swap(x) != (bits & 1 ? 7 : x)) return 8;
        unsigned n = x;
        while (n > 7) {
            n >>= 1;
            if (n <= 42) n ^= 1;
        }
        if (breakloop(x) != n) return 9;
    }
    if (distance(0, UINT32_MAX) != UINT32_MAX || distance(UINT32_MAX, 0) != UINT32_MAX ||
        distance(UINT32_MAX, UINT32_MAX) != 0) return 6;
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
  for name in pid write; do
    ./build.sh --runtime "$destination" "$work/$name.rt" "$work/$destination-$name"
  done
  objects=()
  for name in export word pair eight nested distance chain swap breakloop rounds; do
    file="$work/$destination-$name.o"
    ./build.sh --object "$destination" "$work/$name.rt" "$file"
    objects+=("$file")
  done
  xcrun --sdk "$sdk" clang -arch arm64 -Wall -Wextra -Werror -O2 \
    "$work/caller.c" "${objects[@]}" -o "$work/$destination-caller"
  for name in pair distance chain swap rounds; do
    ./build.sh --verify --linked "$destination" "$work/$name.rt" "$work/$destination-caller"
  done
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

printf 'OK\n' > "$work/expected"
expect_exit 0 "$work/macos-write" > "$work/output"
cmp "$work/expected" "$work/output"
expect_exit 0 xcrun simctl spawn -s "$1" "$work/ios-simulator-write" > "$work/output"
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

expect_pid() {
  local pid=$1
  expect_exit "$((pid > 7 ? ((pid ^ 7) & 255) : 0))" wait "${2:-$pid}"
}
"$work/macos-pid" &
expect_pid "$!"

# simctl has its own PID. Stop its child at launch to read the simulated PID.
xcrun simctl spawn -s -w "$1" "$work/ios-simulator-pid" &
runner=$!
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
for name in pid write; do
  ./build.sh --verify --runtime macos "$work/$name.rt" "$work/macos-$name"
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
reject 'TypeMismatch: in' --verify --runtime macos "$work/other.rt" "$work/macos-write"
sed 's/else { 1 }/else { 3 }/' "$work/write.rt" > "$work/other.rt"
reject 'TypeMismatch: in' --verify --runtime macos "$work/other.rt" "$work/macos-write"
# Change only the import name, keeping the call and result instructions intact.
# The modified copy is solely an input to the verifier.
LC_ALL=C sed 's/_getpid/_getuid/g' "$work/macos-pid" > "$work/wrong-import"
test "$(wc -c < "$work/macos-pid")" -eq "$(wc -c < "$work/wrong-import")"
reject 'TypeMismatch: in' --verify --runtime macos "$work/pid.rt" "$work/wrong-import"
# Redirect LDR X16, [X16] to the adjacent slot at [X16, #8]. Leave the
# indirect symbol table intact so the name and branch still match.
LC_ALL=C sed "s/$(printf '\x10\x02\x40\xf9')/$(printf '\x10\x06\x40\xf9')/g" \
  "$work/macos-pid" > "$work/wrong-pointer"
reject 'TypeMismatch: in' --verify --runtime macos "$work/pid.rt" "$work/wrong-pointer"
reject 'TypeMismatch: in' --verify --runtime ios "$work/pid.rt" "$work/ios-simulator-pid"
sed 's/pid ^ 7/pid ^ 8/' "$work/pid.rt" > "$work/other.rt"
reject 'TypeMismatch: in' --verify --runtime macos "$work/other.rt" "$work/macos-pid"
echo 'fn main() -> u8 { unsafe { core::darwin::getpid() as u8 } }' > "$work/other.rt"
reject 'the goal fails, at' --runtime macos "$work/other.rt" "$work/refused"
grep -Fq '256' "$work/log"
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
# Only the helper's arm taken at zero underflows.
cat > "$work/fault.rt" <<'PROGRAM'
#[unsafe(no_mangle)]
pub extern "C" fn bad(x: u8) -> u8 { subtract(x) }
fn subtract(x: u8) -> u8 { if x == 0 { x - 1 } else { x } }
PROGRAM
reject "other has \`false\` (found)" --object macos "$work/fault.rt" "$work/refused"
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
reject '1 to 8 u32 or u64 arguments' --object macos "$work/other.rt" "$work/refused"
echo '#[unsafe(no_mangle)] pub extern "C" fn mixed(x: u32, y: u64) -> u64 { y }' > "$work/other.rt"
reject 'matching the result' --object macos "$work/other.rt" "$work/refused"
echo '#[unsafe(no_mangle)] pub extern "C" fn addr(x: u32) -> u32 { let p = &raw const x; x }' > "$work/other.rt"
reject 'entry function needs addressable storage' --object macos "$work/other.rt" "$work/refused"
test ! -e "$work/refused"
