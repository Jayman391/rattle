#!/usr/bin/env bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
# Usage: record.sh RUNG OUTDIR
# OUTDIR is for this rung alone (the summary lists every recording in it); use one per rung. Rung 1 builds its original as OUTDIR/hello.
# Records the original of ladder.tsv's rung RUNG, once per run, into OUTDIR/NAME.strace,
# and prints the binary's size and each run's distinct and total system calls.
# Rungs 1, 2 and 4 are recorded with strace. Rungs 3, 5 and 6 keep openat, close or every read, which
# under strace include the loader's, so they are recorded with "tracer record" and printed with
# "tracer calls", under LC_ALL=C: convert those with --threads. TRACER names the tracer (default
# bazel-bin/tools/tracer/tracer, from the workspace root rattle/, as in measure.sh).
# Needs x86-64 Linux (5.11 or later for the tracer) with strace, and gcc for rung 1. Seeded bytes
# come from python3's random.Random(1).
set -euo pipefail
rung=$1 out=$2
here=$(cd "$(dirname "$0")" && pwd)
source "$here/common.sh"
ladder_row "$rung"
TRACER=${TRACER:-bazel-bin/tools/tracer/tracer}
case $TRACER in /*) ;; *) TRACER=$here/../../../$TRACER ;; esac
traced=
case $rung in 3|5|6)
  traced=1
  [ -x "$TRACER" ] || { echo "Rung $rung is recorded with the tracer, and $TRACER is missing. Build //tools/tracer or set TRACER." >&2; exit 1; } ;;
esac
[ "$(uname -sm)" = "Linux x86_64" ] || { echo "Record on native x86-64 Linux." >&2; exit 1; }
mkdir -p "$out"
out=$(cd "$out" && pwd)  # The copy writes its calls to a path that must not depend on where it runs.
[ "$rung" != 1 ] || hello "$out"

# The tracer's copy of the original, which takes its place in the rung's command. Each run overwrites OUTDIR/calls.
if [ -n "$traced" ]; then
  "$TRACER" record "$orig" "$out/recorded" "$out/calls"
  chmod +x "$out/recorded"
  trap 'rm -f "$out/recorded" "$out/calls"' EXIT
fi

rec() {  # rec RUN COMMAND...: one recording named RUN. COMMAND starts with the original.
  local run=$1; shift
  [ ! -e "$out/$run.strace" ] || { echo "$out/$run.strace exists." >&2; exit 1; }
  if [ -n "$traced" ]; then
    shift
    LC_ALL=C "$out/recorded" "$@"
    LC_ALL=C "$TRACER" calls "$out/calls" > "$out/$run.strace"
  else
    strace -xx -s 1000000 -o "$out/$run.strace" -- "$@"
  fi
  grep -Eq '^([0-9]+ )?\+\+\+ exited' "$out/$run.strace" || { echo "$run.strace is incomplete." >&2; exit 1; }
}

# Inputs for rungs 2 to 5.
if [ "$rung" -ge 2 ] && [ "$rung" -le 5 ]; then
  mkdir -p "$out/in"
  : > "$out/in/empty"
  printf 'hello\n' > "$out/in/small"
  seeded 300000 > "$out/in/big"
fi

# The programs are run in OUTDIR and given names relative to it, so that a recording doesn't hold the path of
# the machine it was made on.
cd "$out"
case $rung in
  1) rec hello "$orig" > /dev/null ;;
  2) for f in empty small big; do rec "$f" "$orig" < "$out/in/$f" > /dev/null; done ;;
  3) for f in empty small big; do rec "$f" "$orig" "in/$f" > /dev/null; done ;;
  4) for f in empty small big; do rec "$f" "$orig" -l < "$out/in/$f" > /dev/null; done ;;
  5) for f in empty small big; do rm -f copy; rec "$f" "$orig" "in/$f" copy; cmp "in/$f" copy; done ;;
  6) mkdir -p "$out/in/none" "$out/in/three"
     touch "$out/in/three/a" "$out/in/three/b" "$out/in/three/c"
     for d in none three; do rec "$d" "$orig" "in/$d" | cat > /dev/null; done ;;
esac

echo "$orig: $(stat -c %s "$orig") bytes"
for f in "$out"/*.strace; do
  awk -v f="$(basename "$f")" '{sub(/^[0-9]+ /, "")}  # the tracer starts a line with the thread
    /^[a-z_0-9]+\(/ {split($0, a, "("); n[a[1]]++; t++}
    END {d = 0; for (k in n) d++; print f ": " d " distinct calls, " t " total"}' "$f"
done
