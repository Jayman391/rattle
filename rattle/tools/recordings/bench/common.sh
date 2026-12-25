# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
# What record.sh and measure.sh share. They source it with `here` set to this folder.

# ladder_row RUNG: sets `name` and `orig` from ladder.tsv, or stops.
ladder_row() {
  IFS=$'\t' read -r _ name orig _ < <(awk -F'\t' -v r="$1" '$1 == r' "$here/ladder.tsv") || true
  [ -n "${name:-}" ] || { echo "no rung $1" >&2; exit 1; }
}

# hello DIR: sets `orig` to rung 1's original, DIR/hello, and builds it from hello/hello.c if it is not there.
hello() { orig=$1/hello; [ -x "$orig" ] || gcc -O2 -o "$orig" "$here/hello/hello.c"; }

# seeded BYTES: that many pseudo-random bytes, the same every time. One MiB at a time, since randbytes takes
# less than 256 MiB in one call.
seeded() {
  python3 -c 'import random, sys
r, n = random.Random(1), int(sys.argv[1])
while n > 0:
    sys.stdout.buffer.write(r.randbytes(min(n, 1 << 20)))
    n -= 1 << 20' "$1"
}
