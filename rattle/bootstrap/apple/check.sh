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

for destination in macos ios ios-simulator; do
  ./build.sh "$destination" "$work/main.rt" "$work/$destination"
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
test ! -e "$work/refused"
