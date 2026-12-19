#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Compile a main or exported C functions, or verify bytes in an existing Mach-O file.
set -euo pipefail

verify=false
if [ "${1:-}" = --verify ]; then verify=true; shift; fi
mode=main
artifact=
case "${1:-}" in
  --object) mode=exports; artifact=relocatable; shift ;;
  --linked)
    if ! "$verify"; then echo "--linked requires --verify" >&2; exit 2; fi
    mode=exports; artifact=linked; shift ;;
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
source_path=$2
output_path=$3
if [ ! -f "$source_path" ]; then
  echo "missing source file: $source_path" >&2
  exit 2
fi
if [ "$source_path" -ef "$output_path" ] || [ -d "$output_path" ]; then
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

# Pass raw bytes, never source syntax, through the generated AnTT module.
byte_list() {
  od -An -v -tu1 < "$1" | awk '
    BEGIN { printf "[" }
    { for (i=1; i<=NF; i++) printf " %s,", $i }
    END { print (NR ? " ]" : "]") }
  '
}

string_bytes() {
  printf '%s' "$1" | od -An -v -tu1 | awk '
    BEGIN { printf "[" }
    { for (i=1; i<=NF; i++) printf " %s,", $i }
    END { print (NR ? " ]" : "]") }
  '
}

# Print out-of-line `mod <ident>;` declarations after stripping comments and string/char literals.
scan_mods() {
  awk '
    BEGIN { block = 0; str = 0; chr = 0; raw = "" }
    {
      line = $0
      out = ""
      n = length(line)
      for (i = 1; i <= n; i++) {
        c = substr(line, i, 1)
        nx = (i < n) ? substr(line, i + 1, 1) : ""
        if (block > 0) {
          if (c == "/" && nx == "*") { block++; i++ }
          else if (c == "*" && nx == "/") { block--; i++ }
        } else if (str) {
          if (c == "\\" && i < n) { i++ }
          else if (c == "\"") { str = 0 }
        } else if (chr) {
          if (c == "\\" && i < n) { i++ }
          else if (c == "\047") { chr = 0 }
        } else {
          if (c == "/" && nx == "/") { break }
          else if (c == "/" && nx == "*") { block = 1; i++ }
          else if (c == "\"") { str = 1; out = out " " }
          else if (c == "\047") { chr = 1; out = out " " }
          else { out = out c }
        }
      }
      raw = raw out "\n"
    }
    END {
      while (match(raw, /(^|[^A-Za-z0-9_])(pub[ \t\r\n]+(\([^)]*\)[ \t\r\n]+)?)?mod[ \t\r\n]+[A-Za-z_][A-Za-z0-9_]*[ \t\r\n]*;/)) {
        chunk = substr(raw, RSTART, RLENGTH)
        raw = substr(raw, RSTART + RLENGTH)
        sub(/.*mod[ \t\r\n]+/, "", chunk)
        sub(/[ \t\r\n]*;$/, "", chunk)
        print chunk
      }
    }
  ' "$1"
}

canonical_file() {
  local target=$1 dir base link
  while [ -L "$target" ]; do
    dir=$(cd -P "$(dirname "$target")" && pwd -P)
    link=$(readlink "$target")
    case "$link" in
      /*) target=$link ;;
      *) target=$dir/$link ;;
    esac
  done
  dir=$(cd -P "$(dirname "$target")" && pwd -P)
  base=$(basename "$target")
  printf '%s/%s' "$dir" "$base"
}

crate_entries=""
visited_file=$work/visited
: > "$visited_file"

collect_modules() {
  local file=$1 child_dir=$2 segs=$3
  local canon
  canon=$(canonical_file "$file")
  if grep -Fxq "$canon" "$visited_file"; then
    echo "cyclic mod declaration reaching $canon" >&2
    exit 1
  fi
  printf '%s\n' "$canon" >> "$visited_file"
  crate_entries="${crate_entries}  (${segs}, $(byte_list "$canon")),"$'\n'
  local mod_name f1 f2 next_file next_dir next_segs
  while IFS= read -r mod_name; do
    [ -n "$mod_name" ] || continue
    f1="$child_dir/$mod_name.rt"
    f2="$child_dir/$mod_name/mod.rt"
    if [ -f "$f1" ] && [ -f "$f2" ]; then
      echo "ambiguous module $mod_name: both $f1 and $f2 exist" >&2
      exit 1
    elif [ -f "$f1" ]; then
      next_file=$f1
    elif [ -f "$f2" ]; then
      next_file=$f2
    else
      echo "missing module $mod_name declared in $canon (checked $f1 and $f2)" >&2
      exit 1
    fi
    next_dir="$child_dir/$mod_name"
    if [ "$segs" = "[]" ]; then
      next_segs="[ $(string_bytes "$mod_name") ]"
    else
      next_segs="${segs% ]}, $(string_bytes "$mod_name") ]"
    fi
    collect_modules "$next_file" "$next_dir" "$next_segs"
  done < <(scan_mods "$canon")
}

root_dir=$(cd "$(dirname "$source_path")" && pwd)
collect_modules "$source_path" "$root_dir" "[]"
core_bytes=$(byte_list "$here/core.rt")

if [ "$mode" = exports ]; then
  lower_fn=lower_exports
  lower_type='Outcome (List (List ℕ × ℕ) × List Definition)'
  mir_type='List (List ℕ × ℕ) × List Definition'
  render_expr="RattleApple.render_exports RattleApple.MachO.$artifact $destination mir"
  claim=ImplementsExports
  subject="RattleApple.MachO.$artifact file"
else
  lower_fn=lower_main
  lower_type='Outcome (ℕ × List Definition)'
  mir_type='ℕ × List Definition'
  render_expr="RattleApple.render_main $destination mir"
  claim=ImplementsMain
  subject="file"
fi

cat > "$module" <<SOURCE
from Prim.Native.Nat use ℕ
from RattleApple use $lower_fn
from RattleApple.MachO use $destination
from RattleReference.Encoding.BuiltIn use Definition
from RattleReference.Prelude use Outcome, accepted
from std.List use List, [], ◌∷◌
from std.Logic use ◌×◌

abbrev pub result : $lower_type
result = $lower_fn $destination $core_bytes [
$crate_entries]
SOURCE

evaluate=("$antt" nf --no-cache --whole "$module" result)
lowered=$("${evaluate[@]}")
if [[ "$lowered" != "accepted "* ]]; then
  echo "the reference front end refused this crate: $lowered" >&2
  exit 1
fi

export_names=""
if [ "$mode" = exports ]; then
  export_names=$(printf '%s' "${lowered#accepted }" | LC_ALL=C awk '
    { raw = raw $0 "\n" }
    END {
      cut = index(raw, "RattleReference.Encoding.BuiltIn")
      head = (cut > 0) ? substr(raw, 1, cut - 1) : raw
      out = ""
      while (match(head, /\([0-9][^()]*\[\],[ \t]*[0-9]+\)/)) {
        item = substr(head, RSTART, RLENGTH)
        head = substr(head, RSTART + RLENGTH)
        sub(/,[ \t]*[0-9]+\)$/, "", item)
        name = ""
        while (match(item, /[0-9]+/)) {
          name = name sprintf("%c", substr(item, RSTART, RLENGTH) + 0)
          item = substr(item, RSTART + RLENGTH)
        }
        out = (out == "" ? name : out "," name)
      }
      printf "%s", out
    }
  ')
fi

cat > "$module" <<SOURCE
from Prim.Native.Nat use ℕ
from Prim.Native.String use String
from RattleApple.MachO use $destination
from RattleReference.Encoding.BuiltIn use Definition
from std.List use List, [], ◌∷◌
from std.Logic use ◌×◌
from std.Option use Option

abbrev mir : $mir_type
mir = ${lowered#accepted }
abbrev pub result : Option (String × String)
result = $render_expr
SOURCE

rendered=$("${evaluate[@]}")
if [[ "$rendered" != "some ("* && "$rendered" != "std.Option.some ("* ]]; then
  if [ "$mode" = exports ]; then
    echo "unsupported export ${export_names:-unknown}, got std.Option.none" >&2
  else
    echo "expected a supported fn main() -> u8, got std.Option.none" >&2
  fi
  exit 1
fi

asm_file=$work/program.s
proof_file=$work/proof.txt
printf '%s' "$rendered" | LC_ALL=C awk -v asm_out="$asm_file" -v proof_out="$proof_file" '
  function parse_str(    res, c, esc) {
    while (pos <= len && substr(raw, pos, 1) ~ /[ \t\r\n]/) pos++
    if (substr(raw, pos, 1) != "\"") exit 1
    pos++
    res = ""
    while (pos <= len) {
      c = substr(raw, pos, 1); pos++
      if (c == "\"") return res
      if (c == "\\") {
        esc = substr(raw, pos, 1); pos++
        if (esc == "n") res = res "\n"
        else if (esc == "t") res = res "\t"
        else if (esc == "r") res = res "\r"
        else if (esc == "\"" || esc == "\\") res = res esc
        else res = res "\\" esc
      } else {
        res = res c
      }
    }
    exit 1
  }
  { raw = raw $0 "\n" }
  END {
    sub(/^[ \t\r\n]+/, "", raw)
    sub(/[ \t\r\n]+$/, "", raw)
    if (substr(raw, 1, 17) == "std.Option.some (") inner_start = 18
    else if (substr(raw, 1, 6) == "some (") inner_start = 7
    else exit 1
    if (substr(raw, length(raw), 1) != ")") exit 1
    raw = substr(raw, inner_start, length(raw) - inner_start)
    pos = 1; len = length(raw)
    asm = parse_str()
    while (pos <= len && substr(raw, pos, 1) ~ /[ \t\r\n]/) pos++
    if (substr(raw, pos, 1) != ",") exit 1
    pos++
    proof = parse_str()
    while (pos <= len && substr(raw, pos, 1) ~ /[ \t\r\n]/) pos++
    if (pos <= len) exit 1
    printf "%s", asm > asm_out
    close(asm_out)
    printf "%s", proof > proof_out
    close(proof_out)
  }
'
proof=$(< "$proof_file")

compile_only=
if [ "$artifact" = relocatable ]; then compile_only=-c; fi
if "$verify"; then
  image=$output_path
else
  image=$work/linked
  xcrun --sdk "$sdk" clang -target "$target" ${compile_only:+"$compile_only"} -x assembler "$asm_file" -o "$image"
fi

# Verify the exact Mach-O bytes against the lowered MIR.
if (( $(wc -c < "$image") % 4 )); then
  echo "incomplete Mach-O word" >&2
  exit 1
fi
cat > "$module" <<SOURCE
use Prim.Native.Nat as N
from Prim.Native.Nat use ℕ
from RattleApple use $claim
from RattleApple.MachO use File, $destination
from RattleReference.Encoding.BuiltIn use Definition
from std.List use List, [], ◌∷◌
from std.Path use refl

abbrev mir : $mir_type
mir = ${lowered#accepted }
abbrev file : File
file = [
$(od -An -v -tu4 < "$image" | awk '
  { for (i=1; i<=NF; i++) {
      if (n % 64 == 0) printf "  [ "
      printf "%s, ", $i
      if (++n % 64 == 0) print "],"
    }
  }
  END { if (n % 64) print "]," }
')
]
pub compiled : $claim $destination mir $subject
compiled = $proof
SOURCE
"$antt" check --no-cache "$module"
if ! "$verify"; then mv -- "$image" "$output_path"; fi
