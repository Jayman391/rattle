#!/usr/bin/env bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
# Usage: measure.sh RUNG CRATE_DIR TARGET LOGDIR
# Measures rung RUNG of ladder.tsv, whose crate is in CRATE_DIR and is built by Bazel as TARGET (for example
# //tools/recordings/example/cat:cat), and writes "key<TAB>value" lines to LOGDIR/RUNG.measure.
# Needs x86-64 Linux with GNU tools, taskset, python3, gcc (rung 1) and the Rattle compiler.
# The crate's BUILD file declares the dev build as TARGET and the O3 whole-program build as TARGET.o3
# (program_test with optimize_too = True makes both; see tests/defs.bzl and rules.bzl's `o3` and `whole_program`).
# Run it from anywhere. LOGDIR/RUNG.builds is the agent's build log, so this script logs its builds to RUNG.measure-builds.
set -euo pipefail
export LC_ALL=C  # Decimal points in time's output; the rung 6 command line sets it for ls too.

# Settings, from the environment.
BENCH_LARGE_MIB=${BENCH_LARGE_MIB:-256}  # The large input's size in MiB.
BAZEL=${BAZEL:-bazel}                    # The bazel command, as for build.sh.
CLEAN=${CLEAN:-"$BAZEL clean"}           # Makes the next build of the crate a clean one. It also drops the library's builds.
RATTLE=${RATTLE:-build/rattle}           # The compiler, from the workspace root (rattle/).
TRACER=${TRACER:-bazel-bin/tools/tracer/tracer}
# The compiler's arguments for building the crate with proofs, which the compiler phases are timed on.
# Take them from "bazel build -s TARGET". If unset, the phases are skipped and the measure file says so.
BENCH_COMPILE=${BENCH_COMPILE:-}

# --- Pure functions, tested by bench_test.sh without Linux or Bazel. ---

# run CMD: runs the shell command line CMD. A pipeline's status is that of its last part to fail, so "PROGRAM | cat"
# does not hide a program that crashes.
run() { bash -o pipefail -c "$1"; }

# same_result ORIG_CMD NEW_CMD: succeeds if the two shell command lines write the same bytes to stdout and exit with the same status.
same_result() {
  local so sn a=0 b=0 r
  so=$(mktemp) sn=$(mktemp)
  run "$1" > "$so" 2> /dev/null || a=$?
  run "$2" > "$sn" 2> /dev/null || b=$?
  if cmp -s "$so" "$sn" && [ "$a" = "$b" ]; then r=0; else r=1; fi
  rm -f "$so" "$sn"
  return "$r"
}

# check_same FILE LABEL ORIG_CMD NEW_CMD: if they differ, appends "mismatch<TAB>LABEL" to FILE and returns 1.
check_same() {
  same_result "$3" "$4" || { printf 'mismatch\t%s\n' "$2" >> "$1"; return 1; }
}

# median5 A B C D E: the middle number.
median5() { printf '%s\n' "$@" | sort -g | sed -n 3p; }

# mbps BYTES SECONDS: megabytes (10^6 bytes) per second, one decimal.
mbps() { awk -v b="$1" -v s="$2" 'BEGIN {printf "%.1f\n", b / 1e6 / s}'; }

# shm_room MIB DIR: succeeds if DIR has MIB mebibytes free, else says so on stderr.
shm_room() {
  local have
  have=$(df -Pm "$2" | awk 'NR == 2 {print $4}')
  [ "$have" -ge "$1" ] || { echo "no room in $2: need $1 MiB, have $have MiB." >&2; return 1; }
}

# time_cmd CMD [SETUP]: runs the shell command line SETUP untimed, then prints the seconds CMD takes, its output thrown away.
# Returns CMD's status, so a failed run is never taken for a time.
time_cmd() {
  local TIMEFORMAT=%R
  [ -z "${2:-}" ] || run "$2" > /dev/null 2>&1 || return $?
  { time run "$1" > /dev/null 2>&1; } 2>&1
}

# room_needed RUNG LARGE_MIB: MiB of /dev/shm that the rung needs. Rung 5 holds the input and its copy; all keep a 1 MiB input and some slack.
room_needed() { if [ "$1" = 5 ]; then echo $(($2 * 2 + 4)); else echo $(($2 + 4)); fi; }

# --- The measurement. ---
[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0

[ "$(uname -sm)" = "Linux x86_64" ] || { echo "Measure on native x86-64 Linux." >&2; exit 1; }
rung=$1 crate=$(cd "$2" && pwd) target=$3
mkdir -p "$4"
logdir=$(cd "$4" && pwd)
here=$(cd "$(dirname "$0")" && pwd)
source "$here/common.sh"
ladder_row "$rung"
[ "$rung" != 1 ] || hello "$logdir"
out=$logdir/$rung.measure builds=$logdir/$rung.measure-builds part=$logdir/$rung.measure.partial
die() { echo "$*" >&2; exit 1; }
# Checks that can fail cheaply come before the builds, which take hours.
shm_room "$(room_needed "$rung" "$BENCH_LARGE_MIB")" /dev/shm || exit 1
taskset -c 2 true || die "taskset cannot pin to CPU 2; timing needs at least three CPUs."
shm=$(mktemp -d "/dev/shm/bench-$rung.XXXXXX")  # This run's own, so that two measures of a rung share no inputs.
trap 'rm -rf "$shm" "$part"' EXIT
cd "$here/../../.."  # The Bazel workspace, rattle/.
bin() { echo "bazel-bin/${1#//}" | sed 's|:|/|'; }

# 1. A clean rebuild at dev. If it fails there is no measure file, so no row.
rm -f "$out" "$part"
$CLEAN
./tools/recordings/bench/build.sh "$builds" "$target" || { echo "$target does not build at dev; no measure file." >&2; exit 1; }
dev=$(bin "$target")
kv() { printf '%s\t%s\n' "$1" "$2" >> "$part"; }
kv orig_bytes "$(stat -c %s "$orig")"
kv dev_build_seconds "$(tail -n 1 "$builds" | cut -f2)"

# 2. Lines. Runs.antt is the recordings' evidence, generated, so it is counted apart.
lines() { find "$@" -type f 2> /dev/null | grep -v '/Runs\.antt$' | xargs -r cat | wc -l | tr -d ' '; }
kv src_lines "$(lines "$crate/src")"
kv specs_lines "$(lines "$crate/specs")"
kv proofs_lines "$(lines "$crate/proofs")"
kv runs_antt_lines "$(find "$crate/proofs" -name Runs.antt -exec cat {} + 2> /dev/null | wc -l | tr -d ' ')"

# 3. The O3 whole-program build. A failure is a line, not a stop.
if ./tools/recordings/bench/build.sh "$builds" "$target.o3"; then o3_ok=1; kv o3_build ok; else o3_ok=; kv o3_build failed; fi
kv o3_build_seconds "$(tail -n 1 "$builds" | cut -f2)"
o3=$(bin "$target.o3")

# 4. Inputs in /dev/shm, whose room the start checked.
: > "$shm/empty"
seeded $((1 << 20)) > "$shm/small"
seeded $((BENCH_LARGE_MIB << 20)) > "$shm/large"
if [ "$rung" = 6 ]; then
  mkdir "$shm/dir"; seq 10000 | (cd "$shm/dir" && xargs touch)
fi

# q PATH: PATH quoted for a shell command line.
q() { printf %q "$1"; }
# cmd PROG INPUT COPY: the rung's invocation of PROG as a shell command line, whose stdout is the result.
# PROG is shell text, which q has quoted; INPUT and COPY are paths, quoted here.
cmd() {
  local input copy
  input=$(q "$2") copy=$(q "${3:-}")
  case $rung in
    1) echo "$1" ;;
    2) echo "$1 < $input" ;;
    3) echo "$1 $input" ;;
    4) echo "$1 -l < $input" ;;
    5) echo "$1 $input $copy" ;;
    6) echo "LC_ALL=C $1 $(q "$shm/dir") | cat" ;;
  esac
}
# shown PROG INPUT: cmd, for comparing. Rung 5's result is the copy, so that is printed after, and the status is kept.
shown() {
  local c
  c=$(q "$shm/c")
  if [ "$rung" = 5 ]; then echo "rm -f $c; $(cmd "$1" "$2" "$shm/c"); s=\$?; cat $c; rm -f $c; exit \$s"; else cmd "$1" "$2"; fi
}
if [ "$rung" = 1 ] || [ "$rung" = 6 ]; then inputs=empty; else inputs="empty small large"; fi

# 5. Behaviour first: same bytes out and same status, at dev and at O3. A mismatch stops with no speed figures.
for p in "$dev" ${o3_ok:+"$o3"}; do
  for i in $inputs; do
    check_same "$part" "$p $i" "$(shown "$(q "$orig")" "$shm/$i")" "$(shown "$(q "$p")" "$shm/$i")" || { mv "$part" "$out"; die "mismatch: $p on $i"; }
  done
done

# 6. Speed, pinned to one CPU, on the large input. Rungs 2 to 5 give MB/s of the median of five runs.
# Rungs 1 and 6 do little IO, so they give the time of 1000 runs.
speed() {  # speed KEY PROG
  local c pre=: t=() n s
  c=$(cmd "taskset -c 2 $(q "$2")" "$shm/large" "$shm/copy")
  [ "$rung" != 5 ] || pre="rm -f $(q "$shm/copy")"
  if [ "$rung" = 1 ] || [ "$rung" = 6 ]; then
    s=$(time_cmd "for n in \$(seq 1000); do $c || exit 1; done") || die "$2 failed while timed; no figure."
    kv "$1" "$s s per 1000 runs"
  else
    for n in 1 2 3 4 5; do s=$(time_cmd "$c" "$pre") || die "$2 failed while timed; no figure."; t+=("$s"); done
    kv "$1" "$(mbps $((BENCH_LARGE_MIB << 20)) "$(median5 "${t[@]}")") MB/s"
  fi
}
speed orig_speed "$orig"
speed dev_speed "$dev"
[ -z "$o3_ok" ] || speed o3_speed "$o3"

# 7. Where the dev build's time goes: the tracer on a copy of it, run once on the large input.
if { [ -x "$TRACER" ] || $BAZEL build //tools/tracer; } && "$TRACER" instrument "$dev" "$shm/traced" "$shm/trace" && chmod +x "$shm/traced" && rm -f "$shm/copy" \
   && run "$(cmd "$(q "$shm/traced")" "$shm/large" "$shm/copy") > /dev/null" && "$TRACER" report "$shm/trace" > "$logdir/$rung.profile"; then
  kv profile "$rung.profile"
else
  kv profile failed
fi

# 8. Compiler phases while it builds the crate: the tracer on a copy of the compiler.
if [ -z "$BENCH_COMPILE" ]; then
  kv compiler_phases "skipped: BENCH_COMPILE not set"
elif "$TRACER" instrument "$RATTLE" "$shm/rattle.traced" "$shm/ctrace" tools/tracer/probes/compiler.txt \
     && chmod +x "$shm/rattle.traced" && "$shm/rattle.traced" $BENCH_COMPILE > /dev/null \
     && "$TRACER" report "$shm/ctrace" > "$logdir/$rung.phases"; then
  kv compiler_phases "$rung.phases"
else
  kv compiler_phases failed
fi
mv "$part" "$out"
