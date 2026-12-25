#!/usr/bin/env bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

# Usage: smoke.sh [ANTT] [--check-layout] [macos|ios|ios-simulator FILE]
# Needs build/mounts from bootstrap/mounts/generate.sh. The default runs
# on this Mac. Device builds still need a provisioned app and developer signature.

set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
source "$here/../modules.sh"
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
jq '.name = "Build" | .mounts.RattleMiniArm64Tests = "../tests"
    | .mounts.RattleMiniArm64Proof = "../../proof"
    | .mounts.RattleFunction = "../../../../compiler/backend/refinement/function"' \
  "$here/backend/tests/antt-project.json" > "$work/antt-project.json"

# Evaluates the test library's NAME, of type TYPE, and prints its normal form.
smoke_value() {
  local module=$1 type=$2 value=$3
  printf 'pub mod %s\n' "$module" >> "$work/src/Lib.antt"
  cat > "$work/src/$module.antt" <<SOURCE
from Prim.Native.Nat use ℕ
from RattleDarwinProcess.MachO use $dest
from RattleMiniArm64Tests use smoke_bodies, smoke_piece, smoke_piece_count, smoke_layout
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
  local rows scenario wrap stack check module=$1 image=$2
  rows=$(image_words "$image")
  printf 'pub mod %s\n' "$module" >> "$work/src/Lib.antt"
  cat > "$work/src/$module.antt" <<SOURCE
from Prim.Native.Nat use ℕ, ◌+◌
from RattleDarwinProcess.MachO use $dest, MachOFile, darwin_page_size, matches_executable_bytes
from RattleDarwinProcess.Process use DarwinLaunch, DarwinProcess, DarwinStep, Reachable, image_of_process, init_process, is_valid_launch, with_inputs
from RattleDarwinProcessTests use Reached, run_calls, test_table
from RattleLanguage.Proofs.Options use All
from RattleMini.Code use Code, bytes_before, is_valid
from RattleMiniArm64.Linker use bytes_from_pieces, bytes_from_words
from RattleMiniArm64.MachO use linkedit_layout, payload
from RattleMiniArm64Proof.Placed use AtArm64, loaded_functions
from RattleMiniArm64Proof.Startup use StackRoom, after_args, save_arguments
from RattleMiniArm64Tests use
    MatchesMIR, Overflowed, actions, closed_stdout, constrained_stack, interrupted_dup, match_run,
    other_fd, query_stack, run_guard, run_to_overflow, short_stack, short_write, smoke_image,
    smoke_launch, startup, success, valid_dup
from native.List use drop, replicate, take
from std.Bool use false, true
from std.List use List, [], ◌∷◌
from std.Option use get
from std.Path use refl, ◌≡◌

abbrev layout : ℕ × ℕ × ℕ × ℕ
layout = get ($layout) tt

abbrev file : MachOFile
file = smoke_image $dest layout [
$rows
]

pub same_text : take layout.0 (drop darwin_page_size file.bytes) ≡ bytes_from_words (get ($text_words) tt)
same_text = refl

pub same_payload : payload file.linkedit.fileoff file.bytes ≡ payload file.linkedit.fileoff (bytes_from_pieces [
$expected
])
same_payload = refl

abbrev functions : List (ℕ × Code)
functions = get ($bodies) tt

pub placed : (launch : DarwinLaunch) → is_valid_launch $dest file launch ≡ true
    → All (λ (fn : ℕ × Code). AtArm64 (image_of_process (init_process file launch))
        fn.1 (launch.slide + file.text.vmaddr + fn.0)) functions
unfolding is_valid bytes_before replicate Rattle.object.specs.Code.little_endian
placed launch valid = loaded_functions $dest file launch valid functions refl refl

pub start : (launch : DarwinLaunch) → is_valid_launch $dest file launch ≡ true
    → Reachable (init_process file launch) (after_args file launch)
start = save_arguments $dest file omega refl refl refl

pub one_slot_short : (is_valid_launch $dest file short_stack ≡ true) × ¬ StackRoom file short_stack
unfolding test_table matches_executable_bytes linkedit_layout replicate Rattle.base.specs.Item.child_id
one_slot_short = (refl, omega)

abbrev queried : Reached (init_process file short_stack)
unfolding test_table with_inputs linkedit_layout replicate Rattle.base.specs.Item.child_id
queried = get (query_stack file short_stack) tt
SOURCE
  for scenario in success short_write closed_stdout other_fd interrupted_dup valid_dup; do
    cat >> "$work/src/$module.antt" <<SOURCE

pub launch_$scenario : (is_valid_launch $dest file (smoke_launch $scenario) ≡ true)
    × StackRoom file (smoke_launch $scenario)
unfolding test_table matches_executable_bytes linkedit_layout replicate Rattle.base.specs.Item.child_id
launch_$scenario = (refl, omega)

abbrev entry_$scenario : Reached (init_process file (smoke_launch $scenario))
unfolding test_table with_inputs linkedit_layout replicate Rattle.base.specs.Item.child_id
entry_$scenario = get (startup file layout.2 $scenario) tt

abbrev path_$scenario : Reached entry_$scenario.0
unfolding test_table with_inputs linkedit_layout replicate Rattle.base.specs.Item.child_id
path_$scenario = get (run_calls (actions $scenario) entry_$scenario.0) tt

pub run_$scenario : MatchesMIR file layout.2 $scenario
unfolding test_table with_inputs linkedit_layout replicate Rattle.base.specs.Item.child_id
run_$scenario = match_run file layout.2 $scenario entry_$scenario path_$scenario refl refl refl refl
SOURCE
  done
  for wrap in startup false true; do
    if [[ $wrap == startup ]]; then
      stack=queried.0
      check="run_to_overflow stack_$wrap"
    else
      stack="constrained_stack $wrap entry_success.0"
      check="run_guard layout.3 stack_$wrap"
    fi
    cat >> "$work/src/$module.antt" <<SOURCE

abbrev stack_$wrap : DarwinProcess
stack_$wrap = $stack

abbrev guard_$wrap : Reached stack_$wrap
unfolding test_table with_inputs linkedit_layout replicate Rattle.base.specs.Item.child_id
guard_$wrap = get ($check) tt

overflow_$wrap : Overflowed stack_$wrap guard_$wrap
unfolding test_table with_inputs linkedit_layout replicate Rattle.base.specs.Item.child_id
overflow_$wrap = record {
  no_writes = refl;
  no_calls = refl;
  trapped = DarwinStep.trap_overflow 0 _ 0xd4200020 1 refl refl refl refl refl;
}
SOURCE
  done
  "$antt" check --no-cache "$work/src/$module.antt"
}

bodies=$(smoke_value Bodies 'Option (List (ℕ × RattleMini.Code.Code))' smoke_bodies)
# The smoke fixture has one text batch, immediately after the header.
text_words=$(smoke_value TextWords 'Option (List ℕ)' "smoke_piece $dest 1")
layout=$(smoke_value Layout 'Option (ℕ × ℕ × ℕ × ℕ)' smoke_layout)
count=$(smoke_value Count 'ℕ' smoke_piece_count)
: > "$work/words"
for ((index = 0; index < count; index++)); do
  if (( index == 1 )); then
    piece=$text_words
  else
    piece=$(smoke_value "Piece$index" 'Option (List ℕ)' "smoke_piece $dest $index")
  fi
  case $piece in
    'std.Option.some std.List.[]') continue ;;
    std.Option.some*) ;;
    *) echo "piece $index has no value: $piece" >&2; exit 1 ;;
  esac
  grep -oE '[0-9]+' <<< "${piece#std.Option.some}" >> "$work/words"
done

expected=$(word_rows < "$work/words")
if "$check_only"; then
  check_image Image "$2"
  exit 0
fi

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

# Check the same function theorem as the general assembler.
for input in Whole:source Layout:hints Statics:ids; do
  printf 'pub mod %s\n' "${input%:*}" >> "$work/src/Lib.antt"
  printf 'pub from RattleMiniArm64Tests use smoke_%s as value\n' "${input#*:}" > "$work/src/${input%:*}.antt"
done
cp "$here/Compiled.antt" "$work/src"
printf 'pub mod Compiled\n' >> "$work/src/Lib.antt"
"$antt" check --no-cache -j 4 "$work/src/Compiled.antt"

expect_exit() {
  local status=0
  "$work/smoke" || status=$?
  if (( status != $1 )); then
    echo "expected exit $1, got $status" >&2
    exit 1
  fi
}

# Occupying fd 100 changes F_DUPFD's result. Opening fd 9999 makes dup succeed.
limit=$(ulimit -Sn)
if [[ $limit != unlimited ]] && (( limit < 10000 )); then ulimit -Sn 10000; fi
printf 'ARM64_STAGE0_OK\n' > "$work/expected"
expect_exit 42 > "$work/normal"
expect_exit 1 >&-
expect_exit 2 100</dev/null > "$work/fcntl"
expect_exit 3 9999</dev/null > "$work/dup"
for output in normal fcntl dup; do cmp "$work/expected" "$work/$output"; done
echo "smoke: ARM64_STAGE0_OK, status 42. Closed stdout, busy fd 100 and open fd 9999 exited 1, 2 and 3."
