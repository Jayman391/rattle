#!/usr/bin/env bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
# Usage: record.sh TRACER
# Records /bin/cp with two operands and no option, once per run, into NAME.strace in this folder, as
# ../../record.sh does for rung 5: with "tracer record" and "tracer calls", under LC_ALL=C, in this folder and
# with relative names, so that no recording holds a path of the machine. Makes the inputs in in/ again; they
# are seeded, so they come out the same. Prints each run's status. Needs x86-64 Linux 5.11 or later, python3,
# and a user who is not root (for `unreadable` and `unwritable`).
set -euo pipefail
T=$1
out=$(cd "$(dirname "$0")" && pwd)
cd "$out"
mkdir -p in/dir
: > in/dir/.keep
: > in/empty
printf 'x' > in/one
printf 'hello\n' > in/small
printf 'a longer target\n' > in/longer
python3 -c 'import random, sys
sys.stdout.buffer.write(random.Random(1).randbytes(131073))' > in/over
head -c 131072 in/over > in/full
printf 'secret\n' > in/unreadable
"$T" record /bin/cp "$out/recorded" "$out/calls"
chmod +x recorded
clean() { rm -f "$out/recorded" "$out/calls" "$out/copy" "$out/in/dir/small"; chmod 644 "$out/in/unreadable"; }
trap clean EXIT
export LC_ALL=C
rec() {  # rec RUN SHELL-COMMAND: one recording named RUN, and the status of the original.
  local run=$1 status=0
  sh -c "$2" 2> /dev/null || status=$?
  "$T" calls "$out/calls" > "$out/$run.strace"
  echo "$run: status $status"
}
same() { cmp "$1" copy; }  # the original left the target with the source's content
# The source's content, with no target there.
for f in empty one small full over; do rm -f copy; rec "$f" "./recorded in/$f copy"; same "in/$f"; done
# The source's kind.
rm -f copy
rec missing './recorded in/missing copy'
rec srcdir './recorded in/dir copy'
chmod 000 in/unreadable
rec unreadable './recorded in/unreadable copy'
chmod 644 in/unreadable
rec emptyname './recorded "" copy'
[ ! -e copy ]
# The target's kind.
cp in/small copy
rec exist './recorded in/one copy'; same in/one
cp in/longer copy
rec existlong './recorded in/small copy'; same in/small
cp in/longer copy
rec existempty './recorded in/empty copy'; same in/empty
cp in/longer copy; chmod 000 copy
rec unwritable './recorded in/small copy'
chmod 644 copy; cmp in/longer copy
chmod 444 copy
rec readonly './recorded in/small copy'
chmod 644 copy; cmp in/longer copy
rm -f copy
rec tgtdir './recorded in/small in/dir'; cmp in/small in/dir/small
cp in/longer in/dir/small
rec tgtdirexist './recorded in/small in/dir'; cmp in/small in/dir/small
rm -f in/dir/small
rec nodir './recorded in/small in/nodir/copy'
rec devfull './recorded in/small /dev/full'
rec devfullempty './recorded in/empty /dev/full'
rec devnull './recorded in/small /dev/null'
cp in/small copy
rec same './recorded copy copy'; same in/small
rm -f copy
ln -s in/small copy
rec samelink './recorded in/small copy'
rm -f copy
ln -s gone copy
rec dangling './recorded in/small copy'
rm -f copy
rec closed './recorded in/small copy >&- 2>&-'; same in/small
rm -f copy
