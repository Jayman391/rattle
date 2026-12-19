#!/usr/bin/env bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

# Builds the stage-0 backend's test program (`smoke_source` in backend/tests) with AnTT, signs it
# ad hoc, and runs it on this Mac. It prints ARM64_STAGE0_OK and exits with 42.
# Usage: smoke.sh [ANTT]. Needs build/mounts, which bootstrap/mounts/generate.sh writes.

set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
antt=${1:-$here/../../../antt/target/release/antt}
work=$(mktemp -d "$here/backend/smoke.XXXXXX")
trap 'rm -rf "$work"' EXIT

mkdir "$work/src"
jq '.name = "RattleMiniArm64Smoke" | .mounts.RattleMiniArm64Tests = "../tests"' \
  "$here/backend/tests/antt-project.json" > "$work/antt-project.json"

# Evaluates the test library's NAME, of type TYPE, and prints its normal form.
evaluate() {
  local module=$1 type=$2 value=$3
  printf 'pub mod %s\n' "$module" >> "$work/src/Lib.antt"
  printf 'from Prim.Native.Nat use ℕ\nfrom std.List use List\nfrom std.Option use Option\n' \
    > "$work/src/$module.antt"
  printf 'from RattleMiniArm64Tests use smoke_piece, smoke_piece_count\n\n' >> "$work/src/$module.antt"
  printf 'pub value : %s\nvalue = %s\n' "$type" "$value" >> "$work/src/$module.antt"
  "$antt" nf --whole "$work/src/$module.antt" value 2> "$work/$module.log" \
    || { cat "$work/$module.log" >&2; exit 1; }
}

count=$(evaluate Count 'ℕ' smoke_piece_count)
: > "$work/words"
for ((index = 0; index < count; index++)); do
  piece=$(evaluate "Piece$index" 'Option (List ℕ)' "smoke_piece $index")
  case $piece in
    std.Option.some*) ;;
    *) echo "piece $index has no value: $piece" >&2; exit 1 ;;
  esac
  grep -oE '[0-9]+' <<< "${piece#std.Option.some}" >> "$work/words"
done

# Each word is 8 bytes, least significant first.
{ echo 'obase=16'; cat "$work/words"; } | bc \
  | awk '{ h = sprintf("%016s", $0); gsub(/ /, "0", h); for (i = 15; i >= 1; i -= 2) printf "%s", substr(h, i, 2) }' \
  | xxd -r -p > "$work/smoke"
chmod +x "$work/smoke"
codesign -s - "$work/smoke"
codesign --verify --strict "$work/smoke"

status=0
output=$("$work/smoke") || status=$?
if [[ $output != ARM64_STAGE0_OK || $status != 42 ]]; then
  echo "expected ARM64_STAGE0_OK and status 42, got '$output' and $status" >&2
  exit 1
fi
echo "smoke: ARM64_STAGE0_OK, status 42"
