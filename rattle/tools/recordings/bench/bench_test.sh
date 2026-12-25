#!/usr/bin/env bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
# Tests build.sh's log line and exit status, the shape of ladder.tsv, record.sh's refusal of a rung that needs a missing tracer,
# common.sh, the pure parts of measure.sh and table.sh. Needs python3, and no Linux, strace, gcc, tracer or Bazel.
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT

printf '#!/bin/sh\necho "$@" > "%s/args"\nexit 3\n' "$tmp" > "$tmp/stub"; chmod +x "$tmp/stub"
BAZEL=$tmp/stub ./build.sh "$tmp/log" //x:y --foo && status=0 || status=$?
[ "$status" = 3 ] || { echo "build.sh returned $status, not 3" >&2; exit 1; }
[ "$(cat "$tmp/args")" = "build //x:y --foo" ] || { echo "bazel got: $(cat "$tmp/args")" >&2; exit 1; }
BAZEL=true ./build.sh "$tmp/log" //x:y
[ "$(wc -l < "$tmp/log" | tr -d " ")" = 2 ] || { echo "log does not have two lines" >&2; exit 1; }
awk -F'\t' 'NR==1 && !($3==3 && $4=="//x:y") {exit 1} NR==2 && !($3==0 && $4=="//x:y") {exit 1}
  $1 !~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$/ || $2 !~ /^[0-9]+$/ {exit 1}' "$tmp/log" \
  || { echo "bad log line:" >&2; cat "$tmp/log" >&2; exit 1; }

[ "$(wc -l < ladder.tsv | tr -d " ")" = 7 ] || { echo "ladder.tsv needs 7 lines" >&2; exit 1; }
awk -F'\t' 'NF != 6 || $0 ~ /^$/ {exit 1}' ladder.tsv || { echo "ladder.tsv needs 6 fields per line" >&2; exit 1; }
# record.sh asks for the tracer on rungs 3, 5 and 6, before anything else that it needs.
for rung in 3 5 6; do
  ! TRACER=$tmp/no-tracer ./record.sh "$rung" "$tmp/rec" 2> "$tmp/err" || { echo "record.sh $rung ran without a tracer" >&2; exit 1; }
  grep -q "$tmp/no-tracer is missing" "$tmp/err" || { echo "record.sh $rung: no message about the tracer" >&2; exit 1; }
  [ ! -e "$tmp/rec" ] || { echo "record.sh $rung made its folder without a tracer" >&2; exit 1; }
done
grep -q 'bazel-bin/tools/tracer/tracer' record.sh && grep -q 'chmod +x "$out/recorded"' record.sh || { echo "record.sh lost its tracer default or the chmod" >&2; exit 1; }
# common.sh, as record.sh and measure.sh source it.
here=$PWD
source ./common.sh
ladder_row 2
[ "$name $orig" = "cat-stdin /bin/cat" ] || { echo "ladder_row 2 gave: $name $orig" >&2; exit 1; }
! (ladder_row 9) 2> /dev/null || { echo "ladder_row took rung 9" >&2; exit 1; }
[ "$(seeded 300000 | wc -c | tr -d " ")" = 300000 ] && [ "$(seeded 2097153 | wc -c | tr -d " ")" = 2097153 ] || { echo "seeded: wrong length" >&2; exit 1; }
cmp -s <(seeded 4096) <(seeded 4096) || { echo "seeded is not repeatable" >&2; exit 1; }
# measure.sh's pure functions.
source ./measure.sh || exit 1
printf 'echo hi\n' > "$tmp/a"; printf 'echo ho\n' > "$tmp/b"; printf 'echo hi; echo err >&2\n' > "$tmp/c"; printf 'echo hi; exit 3\n' > "$tmp/d"
same_result "bash $tmp/a" "bash $tmp/c" || { echo "stderr must not count" >&2; exit 1; }
! same_result "bash $tmp/a" "bash $tmp/b" || { echo "differing output not caught" >&2; exit 1; }
! same_result "bash $tmp/a" "bash $tmp/d" || { echo "differing status not caught" >&2; exit 1; }
! same_result "bash $tmp/a | cat" "bash $tmp/d | cat" || { echo "a pipe hid a differing status" >&2; exit 1; }
check_same "$tmp/m" ok "bash $tmp/a" "bash $tmp/c"
[ ! -s "$tmp/m" ] || { echo "a match wrote a line" >&2; exit 1; }
check_same "$tmp/m" big "bash $tmp/a" "bash $tmp/b" && status=0 || status=$?
[ "$status" = 1 ] && [ "$(cut -f1 "$tmp/m")" = mismatch ] || { echo "no mismatch line or status" >&2; exit 1; }
[ "$(median5 9 1 5 3 7)" = 5 ] && [ "$(median5 0.5 0.2 0.9 0.1 0.3)" = 0.3 ] || { echo "median5 wrong" >&2; exit 1; }
[ "$(mbps 268435456 2)" = 134.2 ] || { echo "mbps wrong: $(mbps 268435456 2)" >&2; exit 1; }
time_cmd true | grep -Eq '^[0-9]+\.[0-9]{3}$'  || { echo "time_cmd not a time" >&2; exit 1; }
time_cmd "exit 3" >/dev/null && status=0 || status=$?
[ "$status" = 3 ] || { echo "time_cmd lost the failure: $status" >&2; exit 1; }
time_cmd true "exit 4" >/dev/null && status=0 || status=$?
[ "$status" = 4 ] || { echo "time_cmd ignored a failed setup: $status" >&2; exit 1; }
[ "$(room_needed 5 256)" -ge 512 ] && [ "$(room_needed 2 256)" -ge 256 ] && [ "$(room_needed 5 256)" -gt "$(room_needed 2 256)" ] || { echo "room_needed wrong" >&2; exit 1; }
shm_room 1 "$tmp" || { echo "1 MiB should fit" >&2; exit 1; }
! shm_room 1000000000 "$tmp" 2> "$tmp/err" || { echo "no room not caught" >&2; exit 1; }
grep -q 'no room' "$tmp/err" || { echo "no message" >&2; exit 1; }

# table.sh on a fixture.
mkdir "$tmp/logs"
printf 'agent_tokens\t123456\nagent_seconds\t789\noutcome\tfinished\n' > "$tmp/logs/2.agent"
printf 't\t5\t1\t//x:y\nt\t6\t0\t//x:y\n' > "$tmp/logs/2.builds"
printf 'src_lines\t40\nspecs_lines\t50\nproofs_lines\t60\ndev_speed\t12.5 MB/s\n' > "$tmp/logs/2.measure"
./table.sh "$tmp/logs" > "$tmp/t.tsv"
[ "$(wc -l < "$tmp/t.tsv" | tr -d " ")" = 7 ] || { echo "table needs a header and 6 rows" >&2; exit 1; }
awk -F'\t' 'NR==1 && $1 != "rung" {exit 1}
  NR==3 && !($2=="cat-stdin" && $3==123456 && $4==789 && $5=="finished" && $6==2 && $7==40 && $9==60 && $13=="12.5 MB/s") {exit 1}
  NR==2 && $3 != "-" {exit 1}' "$tmp/t.tsv" || { echo "bad table:" >&2; cat "$tmp/t.tsv" >&2; exit 1; }
./table.sh "$tmp/logs" md | grep -q '^| 2 | cat-stdin | 123456 |' || { echo "bad markdown table" >&2; exit 1; }
echo PASS
