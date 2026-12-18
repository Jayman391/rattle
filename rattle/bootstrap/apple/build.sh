#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Compile a main or a C export, or check the bytes in an existing file.
set -euo pipefail

verify=false
if [ "${1:-}" = --verify ]; then verify=true; shift; fi
product=closed
case "${1:-}" in
  --runtime) product=runtime; shift ;;
  --object) artifact=relocatable; product=object; shift ;;
  --linked)
    if ! "$verify"; then echo "--linked requires --verify" >&2; exit 2; fi
    artifact=linked; product=object; shift ;;
esac
if [ "$#" != 3 ]; then
  echo "usage: $0 [--verify] [--object|--linked|--runtime] macos|ios|ios-simulator SOURCE.rt OUTPUT" >&2
  exit 2
fi
case "$1" in
  macos) destination=mac; sdk=macosx; target=arm64-apple-macos11.0 ;;
  ios) destination=device; sdk=iphoneos; target=arm64-apple-ios14.0 ;;
  ios-simulator) destination=simulator; sdk=iphonesimulator; target=arm64-apple-ios14.0-simulator ;;
  *) echo "unsupported Apple target: $1" >&2; exit 2 ;;
esac
if [ "$2" -ef "$3" ] || [ -d "$3" ]; then
  echo "expected a separate output path" >&2
  exit 2
fi

here=$(cd "$(dirname "$0")" && pwd)
antt=${ANTT:-"$here/../../../antt/target/release/antt"}
mkdir -p "$here/../../build"
work=$(mktemp -d "$here/../../build/apple.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir "$work/src"
cat > "$work/antt-project.json" <<'PROJECT'
{
  "name": "Build",
  "mounts": {
    "RattleApple": "../../bootstrap/apple",
    "RattleIeee": "../../logic/semantics/ieee",
    "RattleIntegers": "../../logic/semantics/integers",
    "RattleLanguage": "../../logic/semantics/language",
    "RattleReference": "../../reference",
    "RattleTrees": "../../logic/semantics/trees",
    "native": "../../antt/lib/native",
    "std": "../../antt/lib"
  },
  "native-extensions": ["nat", "char", "string"]
}
PROJECT
module=$work/src/Lib.antt
# Pass raw bytes, never source syntax, through the generated module.
source_bytes() {
  od -An -v -tu1 < "$1" | awk '
    BEGIN { printf "[" }
    { for (i=1; i<=NF; i++) printf " %s,", $i }
    END { print (NR ? " ]" : "]") }
  '
}

source=$(source_bytes "$2")
input=$product
if [ "$product" = runtime ]; then input="runtime $(source_bytes "$here/core.rt")"; fi
cat > "$module" <<SOURCE
from Prim.Native.Nat use ℕ
from RattleApple use lower, $product
from RattleApple.MachO use $destination
from RattleReference.Encoding.BuiltIn use Definition
from RattleReference.Prelude use Outcome, accepted
from std.List use List, [], ◌∷◌

abbrev pub result : Outcome (List ℕ × ℕ × List Definition)
result = lower $destination ($input) $source
SOURCE

evaluate=("$antt" nf --no-cache --whole "$module" result)
lowered=$("${evaluate[@]}")
if [[ "$lowered" != "accepted "* ]]; then
  echo "the reference front end refused this crate: $lowered" >&2
  exit 1
fi

# As in stage 0, the trusted reference front end hands the proof checker concrete MIR.
symbol=main
if [ "$product" = runtime ]; then
  claim=ImplementsRuntime
  emit=emit_runtime
  output='RattleApple.Emission'
elif [ "$product" = object ]; then
  claim=ImplementsExport
  emit=emit_object
  output='RattleLanguage.Syntax.IntTy × List N.ℕ × Prim.Native.String.String'
  symbol=$(grep -Eo '[0-9]+' <<< "${lowered%%,*}" | awk '{ printf "%c", $1 }')
  if [[ ! "$symbol" =~ ^[a-zA-Z_][a-zA-Z_0-9]*$ ]]; then
    echo "invalid C symbol" >&2
    exit 1
  fi
else
  claim=ImplementsMain
  emit=emit
  output='List N.ℕ'
fi
cat > "$module" <<SOURCE
use Prim.Native.Nat as N
from RattleApple use $claim, $emit
from RattleApple.MachO use File, $destination
from RattleReference.Encoding.BuiltIn use Definition
from std.List use List, [], ◌∷◌
from std.Option use Option
from std.Path use refl

abbrev entry : List N.ℕ × N.ℕ × List Definition
entry = ${lowered#accepted }
abbrev mir : N.ℕ × List Definition
mir = (entry.1, entry.2)
abbrev pub result : Option ($output)
result = $emit $destination mir
SOURCE
result=$("${evaluate[@]}")

# Convert a checked list of decimal byte literals to assembler syntax.
assembly_bytes() {
  if [ "$1" != '[]' ]; then grep -Eo '[0-9]+' <<< "$1" | paste -sd, -; fi
}

compile_only=
subject="file"
if [ "$product" = runtime ]; then
  list='\(([0-9]+ ∷ )+\[\]\)'
  scalar='^std\.Option\.some \(RattleApple\.scalar_code ('"$list"') "([^"]+)"\)$'
  write='^std\.Option\.some \(RattleApple\.write_code ([0-9]+) ('"$list"'|\[\]) ('"$list"')\)$'
  if [[ "$result" =~ $scalar ]]; then
    service=getpid
    hint="refl, refl, ${BASH_REMATCH[3]}"
    routine="RattleApple.getpid ${BASH_REMATCH[1]}"
    bytes=$(assembly_bytes "${BASH_REMATCH[1]}")
  elif [[ "$result" =~ $write ]]; then
    service="write"
    fd=${BASH_REMATCH[1]}
    routine="RattleApple.output $fd ${BASH_REMATCH[2]}"
    buffer=$(assembly_bytes "${BASH_REMATCH[2]}")
    bytes=$(assembly_bytes "${BASH_REMATCH[4]}")
    hint="refl, refl, refl, refl"
  else
    echo "expected one getpid or write call with a byte result, got $result" >&2
    exit 1
  fi
  proof="record {
    target = refl; valid_target = RattleApple.valid; routine = $routine;
    offset = _; stub = _; pointer = _;
    entry = refl; binding = refl; call = refl; aligned = refl; dispatch = refl; load = refl;
    checked = ($hint);
  }"
elif [ "$product" = object ]; then
  pattern='^std\.Option\.some \(RattleLanguage\.Syntax\.(u8|u32|u64), (([0-9]+ ∷ )+\[\]), "([^"]+)"\)$'
  if [[ ! "$result" =~ $pattern ]]; then
    echo "unsupported export $symbol, got $result" >&2
    exit 1
  fi
  ty=${BASH_REMATCH[1]}
  hint=${BASH_REMATCH[4]}
  code=${BASH_REMATCH[2]}
  bytes=$(assembly_bytes "$code")
  compile_only=-c
  subject="RattleApple.MachO.$artifact RattleLanguage.Syntax.$ty entry.0 file"
  proof="RattleApple.verified_object $destination mir $subject ($code)
    refl _ refl refl refl _ refl refl ($hint)"
else
  if ! grep -Exq 'std\.Option\.some \(([0-9]+ ∷ ){9}\[\]\)' <<< "$result"; then
    echo "expected a closed fn main() -> u8 with an empty trace, got $result" >&2
    exit 1
  fi
  bytes=$(assembly_bytes "$result")
  proof="RattleApple.verified $destination mir file ${bytes%%,*} refl refl omega _ refl refl"
  bytes=${bytes#*,}
fi
if "$verify"; then
  image=$3
else
  image=$work/linked
  {
    printf '.text\n.p2align 2\n.globl _%s\n_%s:\n' "$symbol" "$symbol"
    if [ "$product" = runtime ]; then
      printf '%s\n' 'stp x29, x30, [sp, #-16]!' 'mov x29, sp'
      if [ "$service" = write ]; then
        count=$(awk -F, '{ print NF }' <<< "$buffer")
        printf '%s\n' "movz w0, #$fd" 'adr x1, Lbytes' "movz x2, #$count"
      fi
      printf '%s\n' "bl _$service" 'ldp x29, x30, [sp], #16'
      if [ "$service" = write ]; then
        printf '%s\n' 'add x0, x0, #1' 'adr x1, Lresults' 'ldrb w0, [x1, x0]' 'ret' 'Lresults:'
      fi
    fi
    printf '.byte %s\n' "$bytes"
    if [ "$product" = runtime ] && [ "$service" = write ]; then
      printf 'Lbytes:\n'
      if [ -n "$buffer" ]; then printf '.byte %s\n' "$buffer"; fi
      printf '.p2align 2,0\n'
    fi
  } |
    xcrun --sdk "$sdk" clang -target "$target" ${compile_only:+"$compile_only"} -x assembler - -o "$image"
fi

# Check the bytes at LC_MAIN or the exported symbol, including on --verify.
if (( $(wc -c < "$image") % 4 )); then
  echo "incomplete Mach-O word" >&2
  exit 1
fi
{
  printf 'abbrev file : File\nfile = [\n'
  od -An -v -tu4 < "$image" | awk '
    { for (i=1; i<=NF; i++) {
        if (n % 64 == 0) printf "  [ "
        printf "%s, ", $i
        if (++n % 64 == 0) print "],"
      }
    }
    END { if (n % 64) print "]," }
  '
  cat <<SOURCE
]
pub compiled : $claim $destination mir $subject
compiled = $proof
SOURCE
} >> "$module"
"$antt" check --no-cache "$module"
if ! "$verify"; then mv -- "$image" "$3"; fi
