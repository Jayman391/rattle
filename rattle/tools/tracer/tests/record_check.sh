#!/bin/bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

# record_check.sh TRACER RECORDINGS_PY: a recording copy of cat and strace give the same kept calls,
# a recording copy of the shell that traps a signal writes what strace sees it write, and so do one
# that runs a pipeline and its child process, and a program of seven threads, which the converter
# takes as threads of one process.
# Run it by hand, on Linux with strace and gcc.
set -euo pipefail

tracer=$(realpath "$1") converter=$(realpath "$2")
threads=$(dirname "$(realpath "$0")")/record/threads.c
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"
mkdir tracer strace

: > empty.in
printf 'hello\n' > small.in
python3 -c 'import random,sys; sys.stdout.buffer.write(random.Random(1).randbytes(300000))' > full.in

# Writing over a copy keeps it executable, even where chmod does nothing.
cp /usr/bin/true copy
"$tracer" record /bin/cat copy "$work/calls"

# Both write to a pipe, so that cat reads and writes whichever way it would rather copy a file.
for run in empty small full; do
  ./copy < $run.in | cat > $run.out
  cmp $run.in $run.out
  "$tracer" calls calls > tracer/$run.strace
  strace -xx -s 1000000 -o strace/$run.strace /bin/cat < $run.in | cat > /dev/null
  echo "$run: lines tracer $(wc -l < tracer/$run.strace), strace $(wc -l < strace/$run.strace)"
done

# convert SOURCE [FLAG]: the kept calls of its three runs, as SOURCE.antt.
convert() {
  python3 "$converter" convert "$1/empty.strace" "$1/small.strace" "$1/full.strace" \
    --keep read:0,write:1 --module Runs --output "$1.antt" "${@:2}"
}
convert tracer --threads
convert strace

# Lines that start with -- are the header, which names the sources and counts what was dropped.
if diff <(grep -v '^--' tracer.antt) <(grep -v '^--' strace.antt) > difference; then
  echo "RESULT: kept calls are identical"
else
  echo "RESULT: kept calls DIFFER"
  head -c 2000 difference
  exit 1
fi

# A trapped signal. The path that /bin/sh links to, so that the shell is what is recorded.
shell=$(readlink -f /bin/sh)
script='trap "echo caught" USR1; kill -USR1 $$; echo after'
cp /usr/bin/true shell-copy
"$tracer" record "$shell" shell-copy "$work/signal.calls"
./shell-copy -c "$script" > signal.out
"$tracer" calls signal.calls > signal.tracer
strace -f -xx -s 1000000 -o signal.strace "$shell" -c "$script" > signal.ref
cmp signal.out signal.ref

# Without the result, since strace splits a call that another process interrupts.
writes() { grep -o 'write(1, "[^"]*", [0-9]*' "$1" | sort; }
ids() { awk '{print $1}' "$1" | sort -u | wc -l; }
echo "signal: thread ids tracer $(ids signal.tracer), strace $(ids signal.strace);" \
  "writes to 1 tracer $(writes signal.tracer | wc -l), strace $(writes signal.strace | wc -l)"
if [[ $(ids signal.tracer) == $(ids signal.strace) ]] &&
  diff <(writes signal.tracer) <(writes signal.strace) > difference; then
  echo "RESULT: the trapped signal's writes and thread ids are identical"
else
  echo "RESULT: the trapped signal's writes or thread ids DIFFER"
  head -c 2000 difference
  exit 1
fi

# Child processes: one writes for echo, the other becomes cat, whose calls only strace sees.
script='echo hi | cat'
cp /usr/bin/true pipe-copy
"$tracer" record "$shell" pipe-copy "$work/pipe.calls"
./pipe-copy -c "$script" > pipe.out
"$tracer" calls pipe.calls > pipe.tracer
strace -f -xx -s 1000000 -o pipe.strace "$shell" -c "$script" > pipe.ref
cmp pipe.out pipe.ref

# The ids that started a program. For strace the first line is the shell's own start.
started() { awk '$2 ~ /^execve\(/ {print $1}' "$1" | sort -u; }
tail -n +2 pipe.strace > pipe.rest
awk 'NR == FNR {gone[$1]; next} !($1 in gone)' <(started pipe.rest) pipe.rest > pipe.shell
child=$(started pipe.tracer)
echo "pipe: thread ids tracer $(ids pipe.tracer), strace $(ids pipe.strace);" \
  "writes to 1 tracer $(writes pipe.tracer | wc -l), strace less cat $(writes pipe.shell | wc -l)"
if [[ $(ids pipe.tracer) == $(ids pipe.strace) && $child =~ ^[0-9]+$ ]] &&
  grep "^$child " pipe.tracer | tail -n 1 | grep -qE '^[0-9]+ execve\(.*\) = 0$' &&
  diff <(writes pipe.tracer) <(writes pipe.shell) > difference; then
  echo "RESULT: the child processes' writes, thread ids and execve are identical"
else
  echo "RESULT: the child processes' writes, thread ids or execve DIFFER"
  head -c 2000 difference
  grep -n 'clone\|fork\|execve' pipe.tracer | head -n 20
  exit 1
fi

# Threads, whose lines come in any order. The copy runs many times, since threads race.
gcc -O2 -pthread -o threads "$threads"
cp /usr/bin/true threads-copy
"$tracer" record threads threads-copy "$work/threads.calls"
strace -f -xx -s 1000000 -o threads.strace ./threads | sort > threads.ref
for run in $(seq 20); do
  ./threads-copy | sort > threads.out
  cmp threads.out threads.ref
  "$tracer" calls threads.calls > threads.tracer
  if [[ $(ids threads.tracer) != 7 || $(ids threads.strace) != 7 ]] ||
    ! diff <(writes threads.tracer) <(writes threads.strace) > difference; then
    echo "RESULT: run $run of the threads' writes or thread ids DIFFER:" \
      "thread ids tracer $(ids threads.tracer), strace $(ids threads.strace)"
    head -c 2000 difference
    exit 1
  fi
  # The converter takes the recording, and knows the writers for threads of the one process: it
  # refuses their writes for coming from more than one thread, not from another process.
  python3 "$converter" convert threads.tracer --threads --keep read:0 --module Runs --output threads.antt
  if python3 "$converter" convert threads.tracer --threads --keep write:1 --module Runs --output threads.antt 2> refusal ||
    ! grep -q 'more than one thread' refusal; then
    echo "RESULT: run $run: the converter did not take the writers as threads of one process"
    cat refusal
    exit 1
  fi
done
echo "threads: thread ids 7 in both; writes to 1 tracer $(writes threads.tracer | wc -l)," \
  "strace $(writes threads.strace | wc -l); 20 runs"
echo "RESULT: the threads' writes and thread ids are identical, and the converter takes them as threads"
