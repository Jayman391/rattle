#!/usr/bin/env bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
# Usage: record.sh TRACER
# Records /bin/cat with one operand, once per run, into NAME.strace in this folder, as ../../record.sh does
# for rung 3: with "tracer record" and "tracer calls", under LC_ALL=C, in this folder and with relative names,
# so that no recording holds a path of the machine. Makes the inputs in in/ again; they are seeded, so they
# come out the same. Every run is recorded; README.md says which of them are evidence. Needs x86-64 Linux 5.11 or later, python3, and a user who is not root (for `unreadable`).
set -euo pipefail
T=$1
out=$(cd "$(dirname "$0")" && pwd)
cd "$out"
mkdir -p in/dir
: > in/dir/.keep
: > in/empty
printf 'x' > in/one
printf 'hello\n' > in/small
python3 -c 'import random, sys
sys.stdout.buffer.write(random.Random(1).randbytes(131073))' > in/over
head -c 131072 in/over > in/full
printf 'secret\n' > in/unreadable
"$T" record /bin/cat "$out/recorded" "$out/calls"
chmod +x recorded
trap 'rm -f "$out/recorded" "$out/calls" "$out/scratch"; chmod 644 "$out/in/unreadable"' EXIT
export LC_ALL=C
rec() {  # rec RUN SHELL-COMMAND: one recording named RUN, and the status of the original.
  local run=$1 status=0
  sh -c "$2" || status=$?
  "$T" calls "$out/calls" > "$out/$run.strace"
  echo "$run: status $status"
}
rec empty './recorded in/empty > /dev/null'
rec one './recorded in/one > /dev/null'
rec small './recorded in/small > /dev/null'
rec full './recorded in/full > /dev/null'
rec over './recorded in/over > /dev/null'
rec missing './recorded in/missing > /dev/null 2> /dev/null'
rec dir './recorded in/dir > /dev/null 2> /dev/null'
chmod 000 in/unreadable
rec unreadable './recorded in/unreadable > /dev/null 2> /dev/null'
chmod 644 in/unreadable
rec emptyname './recorded "" > /dev/null 2> /dev/null'
rec devfull './recorded in/small > /dev/full 2> /dev/null'
rec closed './recorded in/small >&- 2> /dev/null'
rec dash './recorded - < in/small > /dev/null'
cp in/small scratch
rec same './recorded scratch >> scratch 2> /dev/null'
rec pipe './recorded in/small | cat > /dev/null'
