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
    | .mounts.RattleMiniArm64Proof = "../../proof"
    | .mounts.RattleFunction = "../../../../compiler/backend/refinement/function"' \
  "$here/backend/tests/antt-project.json" > "$work/antt-project.json"

# Evaluates the test library's NAME, of type TYPE, and prints its normal form.
evaluate() {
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
  local rows scenario wrap module=$1 image=$2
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
from Prim.Native.Nat use ℕ, ◌+◌
from RattleDarwinProcess.MachO use $dest, MachOFile, darwin_page_size, matches_executable_bytes
from RattleDarwinProcess.Process use DarwinLaunch, DarwinProcess, DarwinStep, Reachable, image_of_process, init_process, is_valid_launch
from RattleDarwinProcessTests use Reached, run_calls, test_table
from RattleLanguage.Proofs.Options use All
from RattleMini.Code use Code, bytes_before, is_valid
from RattleMiniArm64.Linker use bytes_from_words
from RattleMiniArm64.MachO use linkedit_layout
from RattleMiniArm64Proof.Placed use AtArm64, loaded_functions
from RattleMiniArm64Tests use
    MatchesMIR, Overflowed, constrained_stack, run_guard, actions, after_args, startup, interrupted_dup, match_run, other_fd, save_arguments,
    short_write, closed_stdout, valid_dup, smoke_image, smoke_launch, success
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
SOURCE
  for scenario in success short_write closed_stdout other_fd interrupted_dup valid_dup; do
    cat >> "$work/src/$module.antt" <<SOURCE

pub launch_$scenario : is_valid_launch $dest file (smoke_launch $scenario) ≡ true
unfolding test_table matches_executable_bytes linkedit_layout replicate Rattle.base.specs.Item.child_id
launch_$scenario = refl

abbrev entry_$scenario : Reached (init_process file (smoke_launch $scenario))
unfolding test_table linkedit_layout replicate Rattle.base.specs.Item.child_id
entry_$scenario = get (startup file layout.2 $scenario) tt

abbrev path_$scenario : Reached entry_$scenario.0
unfolding test_table linkedit_layout replicate Rattle.base.specs.Item.child_id
path_$scenario = get (run_calls (actions $scenario) entry_$scenario.0) tt

pub run_$scenario : MatchesMIR file layout.2 $scenario
unfolding test_table linkedit_layout replicate Rattle.base.specs.Item.child_id
run_$scenario = match_run file layout.2 $scenario entry_$scenario path_$scenario refl refl refl refl
SOURCE
  done
  for wrap in false true; do
    cat >> "$work/src/$module.antt" <<SOURCE

abbrev stack_$wrap : DarwinProcess
stack_$wrap = constrained_stack $wrap entry_success.0

abbrev guard_$wrap : Reached stack_$wrap
unfolding test_table linkedit_layout replicate Rattle.base.specs.Item.child_id
guard_$wrap = get (run_guard layout.3 stack_$wrap) tt

overflow_$wrap : Overflowed stack_$wrap guard_$wrap
unfolding test_table linkedit_layout replicate Rattle.base.specs.Item.child_id
overflow_$wrap = record {
  no_writes = refl;
  no_calls = refl;
  trapped = DarwinStep.trap_overflow 0 _ 0xd4200020 1 refl refl refl refl refl;
}
SOURCE
  done
  "$antt" check --no-cache "$work/src/$module.antt"
}

bodies=$(evaluate Bodies 'Option (List (ℕ × RattleMini.Code.Code))' smoke_bodies)
# The smoke fixture has one text batch, immediately after the header.
text_words=$(evaluate TextWords 'Option (List ℕ)' "smoke_piece $dest 1")
layout=$(evaluate Layout 'Option (ℕ × ℕ × ℕ × ℕ)' smoke_layout)
if "$check_only"; then
  check_image Image "$2"
  exit 0
fi

count=$(evaluate Count 'ℕ' smoke_piece_count)
: > "$work/words"
for ((index = 0; index < count; index++)); do
  if (( index == 1 )); then
    piece=$text_words
  else
    piece=$(evaluate "Piece$index" 'Option (List ℕ)' "smoke_piece $dest $index")
  fi
  case $piece in
    'std.Option.some std.List.[]') continue ;;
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

# The source-level theorem is independent of the destination and the signing tool.
printf 'pub mod Functions\n' >> "$work/src/Lib.antt"
cat > "$work/src/Functions.antt" <<'SOURCE'
from Prim.Native.Nat use ℕ, ◌+◌, ◌<◌, ◌^◌, ◌≤◌
from RattleArm64.Processor use arm64
from RattleDarwinProcess.MachO use Destination, darwin_page_size
from RattleDarwinProcess.Process use DarwinLaunch, is_valid_launch
from RattleFunction.Function use Implements
from RattleMiniArm64.Directory use end_of_image, places
from RattleMiniArm64.Linker use bytes_from_pieces
from RattleMiniArm64Proof.Entering use linked_implements, supported
from RattleMiniArm64Proof.Host use mini_abi
from RattleMiniArm64Proof.Linker use Built, Loaded, base, executable, host
from RattleMiniArm64Tests use smoke_source, smoke_ids, smoke_hints
from native.List use get_or
from std.Bool use true
from std.List use List
from std.Path use refl, ◌≡◌

mod _ (dest : Destination) (pieces : List (List ℕ)) (bytes : List ℕ) (launch : DarwinLaunch)
    (built : Built smoke_source smoke_ids smoke_hints dest pieces)
    (valid : is_valid_launch dest (executable smoke_hints dest bytes) launch ≡ true)
    (small : end_of_image smoke_hints.sizes ≤ 2 ^ 31)
    (text : (a : ℕ) → darwin_page_size ≤ a → a < darwin_page_size + smoke_hints.sizes.text
        → get_or bytes a 0 ≡ get_or (bytes_from_pieces pieces) a 0) where
  abbrev program : Loaded
  program = record {
    source = smoke_source; ids = smoke_ids; hints = smoke_hints; dest = dest;
    pieces = pieces; published = bytes; launch = launch;
    built = built; valid = valid; arm = refl; small = small; text = text;
  }

  covers_bodies : supported program ≡ true
  unfolding RattleMini.Control.plan_for RattleMini.Control.size_for RattleMini.Operands.write
      RattleMini.Objects.move RattleMini.Control.homes_from RattleMini.Control.plan_with
      RattleMini.Control.in_group RattleMini.Control.in_groups RattleMini.Simple.simple
      RattleMini.Simple.evaluate RattleMini.Operands.local RattleMini.Statements.Scalars.computed
      RattleMini.Operands.read RattleMini.Objects.get RattleMini.Objects.set RattleMini.Objects.size
      RattleMini.Layouts.extent RattleMini.Settled.settled RattleMini.Layouts.level
      RattleMini.Simple.run_intrinsic RattleMini.Operands.place RattleMini.Operands.read_word
      RattleMini.Operands.item_address RattleMini.Linker.Directory.places
      RattleMini.Linker.Directory.look_up RattleMini.Linker.Directory.hash
      RattleMini.Linker.Directory.same_item RattleMini.Linker.Directory.compare_items
      Rattle.base.specs.Item.child_id
  covers_bodies = refl

  pub functions : (id : ℕ) → Implements
      (arm64 (mini_abi (base program) (places smoke_hints))) (host program).setting id
  functions = linked_implements program covers_bodies
SOURCE
"$antt" check --no-cache -j 4 "$work/src/Functions.antt"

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
