#!/bin/bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

# record_test.sh TRACER: a recording copy of a program behaves as the program.
set -euo pipefail

tracer=$1 copy=$TEST_TMPDIR/copy calls=$TEST_TMPDIR/calls

# record PROGRAM: makes $copy from it.
record() {
  # Writing over a copy keeps it executable, even where chmod does nothing.
  cp /usr/bin/true "$copy"
  "$tracer" record "$1" "$copy" "$calls"
}

record /bin/true
"$copy"

record /bin/cat
[[ $(printf hello | "$copy") == hello ]]

# The calls file has its first line, then cat's calls with the bytes that they moved.
cmp -n 15 "$calls" <(printf 'Rattle calls 1\n')
"$tracer" calls "$calls" > "$TEST_TMPDIR/lines"
grep -qE '^[0-9]+ read\(0, "\\x68\\x65\\x6c\\x6c\\x6f", 131072\) = 5$' "$TEST_TMPDIR/lines"
grep -qE '^[0-9]+ write\(1, "\\x68\\x65\\x6c\\x6c\\x6f", 5\) = 5$' "$TEST_TMPDIR/lines"
grep -qE '^[0-9]+ exit_group\(0\) = \?$' "$TEST_TMPDIR/lines"

# An opened path is kept up to its zero byte.
printf hello > "$TEST_TMPDIR/input"
[[ $("$copy" "$TEST_TMPDIR/input") == hello ]]
path=$(printf %s "$TEST_TMPDIR/input" | od -An -v -t x1 | tr -d ' \n' | sed 's/../\\x&/g')
"$tracer" calls "$calls" > "$TEST_TMPDIR/lines"
grep -qF "openat(AT_FDCWD, \"$path\", " "$TEST_TMPDIR/lines"

# The shell's own handler for a signal runs and returns, and the shell goes on.
record "$(readlink -f /bin/sh)"
[[ $("$copy" -c 'trap "echo caught" USR1; kill -USR1 $$; echo after') == $'caught\nafter' ]]

# A child process is recorded too, up to where it becomes another program.
[[ $("$copy" -c 'echo hi | cat') == hi ]]
"$tracer" calls "$calls" > "$TEST_TMPDIR/lines"
grep -qE '^[0-9]+ execve\(.*\) = 0$' "$TEST_TMPDIR/lines"
[[ $(awk '{print $1}' "$TEST_TMPDIR/lines" | sort -u | wc -l) == 3 ]]

# Closing the descriptor of the calls file ends the program, which is no exit of its own. bash
# closes it, since sh takes one digit there.
record /bin/bash
status=0
"$copy" -c 'exec 1000>&-; echo kept' > "$TEST_TMPDIR/output" || status=$?
[[ $status == 122 ]]
[[ ! -s $TEST_TMPDIR/output ]]
"$tracer" calls "$calls" > "$TEST_TMPDIR/lines"
grep -qE '^[0-9]+ close\(1000\) = 0$' "$TEST_TMPDIR/lines"
grep -q 'exited' "$TEST_TMPDIR/lines" && exit 1

record "$tracer"
status=0
"$tracer" > "$TEST_TMPDIR/expected" 2>&1 || status=$?
"$copy" > "$TEST_TMPDIR/output" 2>&1 && exit 1
[[ $? == "$status" ]]
grep -q usage "$TEST_TMPDIR/output"
cmp "$TEST_TMPDIR/output" "$TEST_TMPDIR/expected"

printf 'not an executable\n' > "$TEST_TMPDIR/text"
"$tracer" record "$TEST_TMPDIR/text" "$copy" "$calls" 2> "$TEST_TMPDIR/error" && exit 1
grep -q "isn't an executable" "$TEST_TMPDIR/error"
exit 0
