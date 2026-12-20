#!/usr/bin/env bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
# Usage: table.sh LOGDIR [md]
# Prints the results table, one row per rung of ladder.tsv, as tab-separated lines, or with "md" as a Markdown table.
# Each cell is a "key<TAB>value" line of LOGDIR/RUNG.agent or RUNG.measure, or the count of lines of the build.sh log RUNG.builds.
# A cell with no source is "-".
set -euo pipefail
logdir=$1 fmt=${2:-tsv}
here=$(cd "$(dirname "$0")" && pwd)

kv() {  # kv FILE KEY
  { [ -f "$1" ] && awk -F'\t' -v k="$2" '$1 == k {print $2; found = 1; exit} END {exit !found}' "$1"; } || echo -
}

row() { local IFS=$'\t'; echo "$*"; }

{
  row rung name agent_tokens agent_seconds outcome build_attempts src_lines specs_lines proofs_lines dev_build_seconds o3_build orig_speed dev_speed o3_speed orig_bytes note
  tail -n +2 "$here/ladder.tsv" | while IFS=$'\t' read -r rung name _; do
    a=$logdir/$rung.agent m=$logdir/$rung.measure
    attempts=-
    [ ! -f "$logdir/$rung.builds" ] || attempts=$(wc -l < "$logdir/$rung.builds" | tr -d ' ')
    row "$rung" "$name" "$(kv "$a" agent_tokens)" "$(kv "$a" agent_seconds)" "$(kv "$a" outcome)" "$attempts" \
      "$(kv "$m" src_lines)" "$(kv "$m" specs_lines)" "$(kv "$m" proofs_lines)" "$(kv "$m" dev_build_seconds)" "$(kv "$m" o3_build)" \
      "$(kv "$m" orig_speed)" "$(kv "$m" dev_speed)" "$(kv "$m" o3_speed)" "$(kv "$m" orig_bytes)" "$(kv "$m" mismatch)"
  done
} | if [ "$fmt" = md ]; then
  awk -F'\t' '{printf "|"; for (i = 1; i <= NF; i++) printf " %s |", $i; print ""}
    NR == 1 {printf "|"; for (i = 1; i <= NF; i++) printf " --- |"; print ""}'
else cat; fi
