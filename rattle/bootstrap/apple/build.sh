#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Compile a main or a C export, or check the bytes in an existing file.
set -euo pipefail

verify=false
if [ "${1:-}" = --verify ]; then verify=true; shift; fi
object=false
case "${1:-}" in
  --object) artifact=relocatable; object=true; shift ;;
  --linked)
    if ! "$verify"; then echo "--linked requires --verify" >&2; exit 2; fi
    artifact=linked; object=true; shift ;;
esac
if [ "$#" != 3 ]; then
  echo "usage: $0 [--verify] [--object|--linked] macos|ios|ios-simulator SOURCE.rt OUTPUT" >&2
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
{
  cat <<SOURCE
from Prim.Native.Nat use ℕ
from RattleApple use lower
from RattleApple.MachO use $destination
from RattleReference.Encoding.BuiltIn use Definition
from RattleReference.Prelude use Outcome, accepted
from std.List use List, [], ◌∷◌

abbrev source : List ℕ
SOURCE
  # Pass raw bytes, never source syntax, through the generated module.
  printf 'source = [ '
  od -An -v -tu1 < "$2" | awk '{for (i=1; i<=NF; i++) printf "%s, ", $i}'
  cat <<SOURCE
]
abbrev pub result : Outcome (List ℕ × ℕ × List Definition)
result = lower $destination std.Bool.$object source
SOURCE
} > "$module"
evaluate=("$antt" nf --no-cache --whole "$module" result)
lowered=$("${evaluate[@]}")
if [[ "$lowered" != "accepted "* ]]; then
  echo "the reference front end refused this crate: $lowered" >&2
  exit 1
fi

# As in stage 0, the trusted reference front end hands the proof checker concrete MIR.
if "$object"; then
  claim=ImplementsExport
  certify=verified_object
  emit=emit_object
  output='RattleLanguage.Syntax.IntTy × List N.ℕ × Prim.Native.String.String'
  symbol=$(grep -Eo '[0-9]+' <<< "${lowered%%,*}" | awk '{ printf "%c", $1 }')
  if [[ ! "$symbol" =~ ^[a-zA-Z_][a-zA-Z_0-9]*$ ]]; then
    echo "invalid C symbol" >&2
    exit 1
  fi
else
  claim=ImplementsMain
  certify=verified
  emit=emit
  output='List N.ℕ'
  symbol=main
fi
cat > "$module" <<SOURCE
use Prim.Native.Nat as N
from RattleApple use $claim, $emit, $certify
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
if "$object"; then
  pattern='^std\.Option\.some \(RattleLanguage\.Syntax\.(u8|u32|u64), (([0-9]+ ∷ )+\[\]), "([^"]+)"\)$'
  if [[ ! "$result" =~ $pattern ]]; then
    echo "unsupported export $symbol, got $result" >&2
    exit 1
  fi
  ty=${BASH_REMATCH[1]}
  hint=${BASH_REMATCH[4]}
  bytes=$(grep -Eo '[0-9]+' <<< "${BASH_REMATCH[2]}" | paste -sd, -)
  compile_only=-c
  subject="RattleApple.MachO.$artifact RattleLanguage.Syntax.$ty entry.0 file"
  proof="[ ${bytes//,/, } ] refl _ refl refl refl _ refl refl ($hint)"
else
  if ! grep -Exq 'std\.Option\.some \(([0-9]+ ∷ ){9}\[\]\)' <<< "$result"; then
    echo "expected a closed fn main() -> u8 with an empty trace, got $result" >&2
    exit 1
  fi
  bytes=$(grep -Eo '[0-9]+' <<< "$result" | paste -sd, -)
  compile_only=
  subject="file"
  proof="${bytes%%,*} refl refl omega _ refl refl"
  bytes=${bytes#*,}
fi
if "$verify"; then
  image=$3
else
  image=$work/linked
  printf '.text\n.p2align 2\n.globl _%s\n_%s:\n.byte %s\n' "$symbol" "$symbol" "$bytes" |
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
compiled = $certify $destination mir $subject $proof
SOURCE
} >> "$module"
"$antt" check --no-cache "$module"
if ! "$verify"; then mv -- "$image" "$3"; fi
