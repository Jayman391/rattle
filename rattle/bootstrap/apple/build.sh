#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Compile one closed crate and certify the linked entry point, or recheck an existing image.
set -euo pipefail

verify=false
if [ "${1:-}" = --verify ]; then verify=true; shift; fi
if [ "$#" != 3 ]; then
  echo "usage: $0 [--verify] macos|ios|ios-simulator SOURCE.rt EXECUTABLE" >&2
  exit 2
fi
case "$1" in
  macos) destination=mac; sdk=macosx; target=arm64-apple-macos11.0 ;;
  ios) destination=device; sdk=iphoneos; target=arm64-apple-ios14.0 ;;
  ios-simulator) destination=simulator; sdk=iphonesimulator; target=arm64-apple-ios14.0-simulator ;;
  *) echo "unsupported Apple target: $1" >&2; exit 2 ;;
esac
if [ "$2" -ef "$3" ] || [ -d "$3" ]; then
  echo "expected a separate executable path" >&2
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
abbrev pub result : Outcome (ℕ × List Definition)
result = lower $destination source
SOURCE
} > "$module"
evaluate=("$antt" nf --no-cache --whole "$module" result)
lowered=$("${evaluate[@]}")
if [[ "$lowered" != "accepted "* ]]; then
  echo "the reference front end refused this crate: $lowered" >&2
  exit 1
fi

# As in stage 0, the trusted reference front end hands the proof checker concrete MIR.
cat > "$module" <<SOURCE
from Prim.Native.Nat use ℕ
from RattleApple use ImplementsMain, emit, verified
from RattleApple.MachO use File, $destination
from RattleReference.Encoding.BuiltIn use Definition
from std.List use List, [], ◌∷◌
from std.Option use Option
from std.Path use refl

abbrev mir : ℕ × List Definition
mir = ${lowered#accepted }
abbrev pub result : Option (List ℕ)
result = emit $destination mir
SOURCE
result=$("${evaluate[@]}")
if ! grep -Exq 'std\.Option\.some \(([0-9]+ ∷ ){9}\[\]\)' <<< "$result"; then
  echo "expected a closed fn main() -> u8 with an empty trace, got $result" >&2
  exit 1
fi
numbers=$(printf '%s\n' "$result" | grep -Eo '[0-9]+')
status=$(head -1 <<< "$numbers")
if "$verify"; then
  image=$3
else
  image=$work/linked
  bytes=$(tail -n +2 <<< "$numbers" | paste -sd, -)
  printf '.text\n.p2align 2\n.globl _main\n_main:\n.byte %s\n' "$bytes" |
    xcrun --sdk "$sdk" clang -target "$target" -x assembler - -o "$image"
fi

# Re-read the file after linking. The proof checks the platform, the executable
# mapping, LC_MAIN and the instructions at that offset, including on --verify.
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
pub compiled : ImplementsMain $destination mir file
compiled = verified $destination mir file $status refl refl omega refl
SOURCE
} >> "$module"
"$antt" check --no-cache "$module"
if ! "$verify"; then mv -- "$image" "$3"; fi
