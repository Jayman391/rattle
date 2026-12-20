#!/bin/bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

# calls_test.sh TRACER: tracer calls prints a file of calls as strace lines, or refuses it whole.
set -euo pipefail

tracer=$1 calls=$TEST_TMPDIR/calls out=$TEST_TMPDIR/out

# word NUMBER: its 8 bytes, little-endian. A negative number is in two's complement.
word() {
  local shift
  for ((shift = 0; shift < 64; shift += 8)); do
    printf "\\$(printf %03o $((($1 >> shift) & 255)))"
  done
}

# record THREAD NUMBER A B C D E F RESULT [PAYLOAD]: one record, whose payload is printf's PAYLOAD.
record() {
  local payload=${10-} number
  for number in "${@:1:9}"; do
    word "$number"
  done
  word "$(printf "$payload" | wc -c)"
  printf "$payload"
}

# expect [LINE..]: tracer calls prints exactly these lines for $calls.
expect() {
  "$tracer" calls "$calls" > "$out"
  if (($#)); then printf '%s\n' "$@"; fi | cmp - "$out"
}

# refused: tracer calls fails on $calls, and prints no lines.
refused() {
  if "$tracer" calls "$calls" > "$out"; then
    exit 1
  fi
  [[ ! -s $out ]]
}

magic='Rattle calls 1\n'

{ printf "$magic"; record 7 0 3 4096 10 0 0 0 2 'hi'; } > "$calls"
expect '7 read(3, "\x68\x69", 10) = 2'

{ printf "$magic"; record 7 0 3 4096 10 0 0 0 0; } > "$calls"
expect '7 read(3, "", 10) = 0'

{ printf "$magic"; record 7 0 99 4096 10 0 0 0 -9; } > "$calls"
expect '7 read(99, "", 10) = -9'

{ printf "$magic"; record 8 1 1 4096 2 0 0 0 2 'ok'; } > "$calls"
expect '8 write(1, "\x6f\x6b", 2) = 2'

{ printf "$magic"; record 7 9999 1 2 3 4 5 255 0; } > "$calls"
expect '7 syscall_9999(0x1, 0x2, 0x3, 0x4, 0x5, 0xff) = 0'

# The status is masked to 8 bits, so 259 is 3.
{ printf "$magic"; record 7 231 259 0 0 0 0 0 0; } > "$calls"
expect '7 exit_group(3) = ?' '7 +++ exited with 3 +++'

# exit ends one thread, so no exit line follows it.
{ printf "$magic"; record 7 60 5 0 0 0 0 0 0; record 8 231 3 0 0 0 0 0 0; } > "$calls"
expect '7 exit(5) = ?' '8 exit_group(3) = ?' '8 +++ exited with 3 +++'

{
  printf "$magic"
  record 7 257 -100 4096 0x80000 0 0 0 3 'a/b\000'
  record 7 257 3 4096 0x241 420 0 0 -2 'c'
  record 7 3 4 0 0 0 0 0 0
} > "$calls"
expect \
  '7 openat(AT_FDCWD, "\x61\x2f\x62", 0x80000, 0) = 3' \
  '7 openat(3, "\x63", 0x241, 0644) = -2' \
  '7 close(4) = 0'

printf "$magic" > "$calls"
expect

{ printf 'Rattle calls 2\n'; record 7 3 4 0 0 0 0 0 0; } > "$calls"
refused

{ printf "$magic"; record 7 3 4 0 0 0 0 0 0; word 7; word 3; word 4; word 0; word 0; } > "$calls"
refused

{ printf "$magic"; record 7 3 4 0 0 0 0 0 0; for number in 7 0 3 4096 10 0 0 0 5 5; do word $number; done; printf he; } > "$calls"
refused
