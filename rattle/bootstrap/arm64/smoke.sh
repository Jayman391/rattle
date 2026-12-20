#!/usr/bin/env bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

# Usage: smoke.sh [ANTT] [--check-layout] [macos|ios|ios-simulator FILE]
# Needs build/mounts from bootstrap/mounts/generate.sh. The default runs
# on this Mac. Device builds still need a provisioned app and developer signature.

set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
antt=$here/../../../antt/target/release/antt
case ${1-} in
  ""|macos|ios|ios-simulator|--check-layout) ;;
  *) antt=$1; shift ;;
esac
check_only=false
if [[ ${1-} == --check-layout ]]; then check_only=true; shift; fi
if (( $# != 2 )) && { (( $# != 0 )) || "$check_only"; }; then
  echo "usage: $0 [ANTT] [--check-layout] [macos|ios|ios-simulator FILE]" >&2
  exit 2
fi
case ${1-macos} in
  macos) dest=mac ;;
  ios) dest=device ;;
  ios-simulator) dest=simulator ;;
  *) echo "unknown destination: $1" >&2; exit 2 ;;
esac
work=$(mktemp -d "$here/backend/smoke.XXXXXX")
trap 'rm -rf "$work"' EXIT

mkdir "$work/src"
jq '.name = "RattleMiniArm64Smoke" | .mounts.RattleMiniArm64Tests = "../tests"
    | .mounts.RattleDarwinProcessTests = (.mounts.RattleDarwinProcess + "/tests")' \
  "$here/backend/tests/antt-project.json" > "$work/antt-project.json"

# Evaluates the test library's NAME, of type TYPE, and prints its normal form.
evaluate() {
  local module=$1 type=$2 value=$3
  printf 'pub mod %s\n' "$module" >> "$work/src/Lib.antt"
  cat > "$work/src/$module.antt" <<SOURCE
from Prim.Native.Nat use ℕ
from RattleDarwinProcess.MachO use $dest
from RattleMiniArm64Tests use smoke_piece, smoke_piece_count, smoke_layout
from std.List use List
from std.Option use Option

pub value : $type
value = $value
SOURCE
  "$antt" nf --no-cache --whole "$work/src/$module.antt" value 2> "$work/$module.log" || {
    cat "$work/$module.log" >&2
    "$antt" check --no-cache "$work/src/$module.antt" >&2
    exit 1
  }
}

# Feed back the file itself as bounded rows of little-endian words. Signing
# changes the header, so each image must pass its own check.
check_image() {
  local rows module=$1 image=$2
  if (( $(wc -c < "$image") % 8 )); then
    echo "incomplete Mach-O word" >&2
    exit 1
  fi
  rows=$(od -An -v -tu8 < "$image" | awk '
    { for (i = 1; i <= NF; i++) {
        if (n % 64 == 0) printf "  [ "
        printf "%s, ", $i
        if (++n % 64 == 0) print "],"
      }
    }
    END { if (n % 64) print "]," }
  ')
  printf 'pub mod %s\n' "$module" >> "$work/src/Lib.antt"
  cat > "$work/src/$module.antt" <<SOURCE
from RattleDarwinProcess.MachO use $dest, MachOFile, matches_executable_bytes
from RattleDarwinProcess.Process use DarwinLaunch, Reachable, init_process, is_valid_launch
from RattleDarwinProcessTests use test_launch, test_island
from RattleMiniArm64.MachO use linkedit_layout, main_stack_size
from RattleMiniArm64Tests use after_args, save_arguments, smoke_image
from native.List use replicate
from std.Bool use true
from std.List use [], ◌∷◌
from std.Path use refl, ◌≡◌

abbrev file : MachOFile
file = smoke_image $dest $layout [
$rows
]

pub launchable : is_valid_launch $dest file (record test_launch { stack_size = main_stack_size }) ≡ true
unfolding matches_executable_bytes linkedit_layout replicate Rattle.base.specs.Item.child_id
launchable = grind_qf only test_island

pub start : (launch : DarwinLaunch) → is_valid_launch $dest file launch ≡ true
    → Reachable (init_process file launch) (after_args file launch)
start = save_arguments $dest file omega refl refl refl
SOURCE
  "$antt" check --no-cache "$work/src/$module.antt"
}

layout=$(evaluate Layout 'ℕ × ℕ' smoke_layout)
if "$check_only"; then
  check_image Image "$2"
  exit 0
fi

count=$(evaluate Count 'ℕ' smoke_piece_count)
: > "$work/words"
for ((index = 0; index < count; index++)); do
  piece=$(evaluate "Piece$index" 'Option (List ℕ)' "smoke_piece $dest $index")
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

check_image Unsigned "$work/smoke"
codesign -s - "$work/smoke"
codesign --verify --strict "$work/smoke"
check_image Signed "$work/smoke"
if (( $# == 2 )); then
  mv -- "$work/smoke" "$2"
  echo "checked $1 layout in $2"
  exit 0
fi

status=0
output=$("$work/smoke") || status=$?
if [[ $output != ARM64_STAGE0_OK || $status != 42 ]]; then
  echo "expected ARM64_STAGE0_OK and status 42, got '$output' and $status" >&2
  exit 1
fi
echo "smoke: ARM64_STAGE0_OK, status 42"
