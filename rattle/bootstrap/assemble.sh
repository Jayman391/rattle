#!/usr/bin/env bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

# assemble.sh OUTPUT [linux|macos|ios|ios-simulator]
# Compile the MIR in this folder's Whole module to an executable.
#
# The program has the statics that it reaches, or those whose ids are in the file `statics`, in order.

set -euo pipefail
shopt -s inherit_errexit

here=$(dirname "$(realpath "$0")") output=$(realpath "$1")
case ${2:-linux} in
  linux) dest=; arch=x86_64; page=4096; theorem=$here/Compiled.antt ;;
  macos) dest=mac ;;
  ios) dest=device ;;
  ios-simulator) dest=simulator ;;
  *) echo "unsupported stage 0 target: $2" >&2; exit 2 ;;
esac
export dest imports=$here/imports
source "$here/modules.sh"
rm -f "$output"

# Hints for the backend, which checks them. Each round surveys the items that the last one found.
survey() {
  echo "$2" | evaluate "$1" 'List String' "${@:3}"
  tr ';' '\n' < "$1" | grep -oE '(needs|code|stub|missing|constant|data|zeros|local) [^"]*[^" ]' > "$1.lines" || [ $? = 1 ]
}
survey_batch() { survey "Survey$1" "survey Whole [ $(paste -sd, "$1") ]" Whole; }
export -f survey survey_batch

rm -f _* Survey* Entries* Piece* Count src/{StepSurvey,StepPiece,Entries}*
sed -Ei '/Survey|Piece|Entries|Compiled|^pub mod Image$/d' src/Lib.antt
if [[ -n $dest ]]; then
  arch=apple_arm64
  page=16384
  theorem=$here/arm64/Compiled.antt
  sed -E 's/^from RattleMini\.(Linker|Survey|Program) use /from RattleMiniArm64.\1 use /' "$imports" > _imports
  echo "from RattleDarwinProcess.MachO use $dest" >> _imports
  imports=$PWD/_imports
fi
survey SurveyRuntime "survey_runtime"
survey SurveyMain "first_need Whole" Whole
[ ! -e statics ] || sed 's/^/needs static_item /' statics > SurveyStatics.lines
: > seen
for ((round = 1000; ; round++)); do
  sed -n 's/^needs //p' Survey*.lines | sort -u | comm -23 - seen > new
  [ -s new ] || break
  count=$(wc -l < new)
  echo "survey: $count items" >&2
  sort -o seen seen new
  lines=$(((count + JOBS - 1) / JOBS))
  split --lines=$((lines < 40 ? 40 : lines > ${BATCH:=300} ? BATCH : lines)) new "_${round}_"
  printf '%s\n' "_${round}_"* | each survey_batch
done

# Each line has an item's kind, hash, size, alignment and count of pointers, and then the item.
cat Survey*.lines | grep -v '^needs' | sort -u | sort -s -k2,2n > items
if grep '^missing' items | cut -d' ' -f6- | sed 's/^/error: the program needs, and has no MIR or layout for, /' | grep . >&2; then exit 1; fi
if cut -d' ' -f2 items | uniq -d | sed 's/^/error: two items have the hash /' | grep . >&2; then exit 1; fi
grep '^stub' items | cut -d' ' -f6- > stubs || :
echo "$(wc -l < stubs) functions aren't compiled, and overflow if they are called; $PWD/stubs lists them" >&2

# Writes a module of entries for each batch, and the term for the hints.
awk -v page="$page" -v apple="$dest" -v batch="$BATCH" -v bytes="${BATCH_BYTES:-300000}" '
  function pages(size) { return (int(size / page) + 1) * page }
  function entries(low, high,   middle) {
    if (low > high) return "no_entries"
    middle = int((low + high) / 2)
    return "(entry " entries(low, middle - 1) " " key[middle] " (at (" item[middle] ") " offset[middle] ") " entries(middle + 1, high) ")"
  }
  function batches(low, high,   middle) {
    if (low == high) return term[low]
    middle = int((low + high + 1) / 2)
    return "(split " batches(low, middle - 1) " " first_key[middle] " " start[middle] " " batches(middle, high) ")"
  }
  function lay(section, cursor,   low, n, i, w, count) {
    low = made + 1
    for (i = 1; i <= lines[section] || made < low; ) {
      start[++made] = cursor; count = 0
      for (n = 0; n < batch && cursor - start[made] < bytes && i <= lines[section]; i++) {
        split(line[section, i], w, " ")
        key[++n] = w[2]; offset[n] = int((cursor + w[4] - 1) / w[4]) * w[4]
        item[n] = substr(line[section, i], length(w[1] w[2] w[3] w[4] w[5]) + 6)
        cursor += slot(w[3], w[4]); count += 24 * w[5]
      }
      first_key[made] = key[1]
      print entries(1, n) > ("Entries" made); close("Entries" made)
      term[made] = "(batch (record { start = " start[made] "; end = " cursor "; pointers = " count "; entries = λ _. Entries" made " }))"
    }
    return batches(low, made)
  }
  function slot(size, align,   room) { room = int((size + align + 14) / 16) * 16; return room < 16 ? 16 : room }
  { section = $1 == "stub" ? "code" : $1; line[section, ++lines[section]] = $0; size[section] += slot($3, $4); pointers += 24 * $5 }
  END {
    if (apple != "") {
      text = page; rodata = text + pages(size["code"]) + page + pages(pointers)
      data = rodata + pages(size["constant"])
    } else {
      rodata = page + pages(pointers); text = rodata + pages(size["constant"])
      data = text + pages(size["code"])
    }
    bss = data + pages(size["data"]); locals = bss + pages(size["zeros"]) + page
    printf "record { sizes = record { pointers = %d; rodata = %d; text = %d; variables = %d; bss = %d; locals = %d };",
      pointers, size["constant"], size["code"], size["data"], size["zeros"], size["local"]
    printf " rodata = %s; text = %s;", lay("constant", rodata), lay("code", text)
    printf " variables = %s; bss = %s; locals = %s }\n", lay("data", data), lay("zeros", bss), lay("local", locals)
  }' items > Layout
for entries in Entries*; do define "$entries" Entries < "$entries"; done
define Layout Hints Entries* < Layout
# The ids go in a search tree, which has to be given them out of order.
[ -e statics ] && listed=$(cat statics) || listed=$(sed -n '/ static_item 2001$/d; s/.* static_item //p' items |
  awk '{ print NR * 7919 % 10007, $1 }' | sort -n | cut -d' ' -f2)
list $listed | define Statics 'List ℕ'

# The theorem's other premise.
printf '%s\n' 'from Build.Whole use value as Whole' "from RattleLanguage.Target use $arch" 'from std.Path use refl, ◌≡◌' \
  "pub value : Whole.declarations.target ≡ $arch" 'value = refl' > src/Target.antt
grep -qx 'pub mod Target' src/Lib.antt || echo 'pub mod Target' >> src/Lib.antt
"$ANTT" check --step-limit 400000000000 --memory-limit 256GiB src/Target.antt > target.log 2>&1 || { cat target.log >&2; exit 1; }

# Image imports the Apple theorem below, once the signed file is available.
cp "$theorem" src
echo 'pub mod Compiled' >> src/Lib.antt
if [[ -z $dest ]]; then
  "$ANTT" check --step-limit 400000000000 --memory-limit 256GiB src/Compiled.antt > proof.log 2>&1 || { cat proof.log >&2; exit 1; }
fi

# The executable. The backend's theorem is about these pieces, in order, if each has a value.
piece() {
  echo "piece Whole Statics Layout ${dest:+$dest }$1" | evaluate "Piece$1" 'Option (List ℕ)' Whole Statics Layout
  [ "$(grep -c '' "Piece$1")" = 1 ] && grep -qxE 'some (\[\]|\(([0-9]+ ∷ )+\[\]\))' "Piece$1" ||
    { echo "error: piece $1 has no value" >&2; return 1; }
}
export -f piece
echo "piece_count Layout" | evaluate Count ℕ Layout
[ "$(grep -c '' Count)" = 1 ]
grep -qxE "[0-9]+" Count
count=$(cat Count)
echo "code: $count pieces" >&2
seq 0 $((count - 1)) | each piece
for ((index = 0; index < count; index++)); do
  { grep -oE '[0-9]+' "Piece$index" || [ $? = 1 ]; } | xargs -r printf '%016X\n'
done | sed -E 's/(..)(..)(..)(..)(..)(..)(..)(..)/\8\7\6\5\4\3\2\1/' | basenc --base16 --decode > executable

# Keep the linker output intact until the signed copy has passed the checks.
check_apple() {
  local file index
  cp executable signed
  codesign -s - signed
  codesign --verify --strict signed
  cat > src/Image.antt <<SOURCE
from Prim.Native.Nat use ℕ, ◌^◌, ◌≤◌
from Build.Compiled use Contract, compiled, contents
from Build.Layout use value as hints
from Build.Statics use value as ids
from Build.Whole use value as source
from RattleDarwinProcess.MachO use $dest, is_valid_executable, matches_executable_bytes
from RattleDarwinProcess.Process use DarwinLaunch, is_valid_launch
from RattleMiniArm64.Directory use end_of_image, offset_of
from RattleMiniArm64.Linker use bytes_from_pieces
from RattleMiniArm64.MachO use linkedit_layout
from RattleMiniArm64Proof.Linker use Built, executable as macho
from native.List use replicate
from std.Bool use true
from std.List use List, [], ◌∷◌
from std.Path use refl, ◌≡◌

pub small : end_of_image hints.sizes ≤ 2 ^ 31
small = omega

abbrev pieces : List (List ℕ)
pieces = [
SOURCE
  # Preserve piece boundaries so Built refers to each individual linker job.
  for ((index = 0; index < count; index++)); do
    sed -E 's/^some (.*)$/  \1,/' "Piece$index"
  done >> src/Image.antt
  echo ']' >> src/Image.antt
  for file in executable signed; do
    {
      echo "abbrev $file : List ℕ"
      echo "$file = bytes_from_pieces ["
      image_words "$file"
      echo ']'
      echo "pub valid_$file : is_valid_executable $dest (macho hints $dest $file) ≡ true"
      echo 'unfolding matches_executable_bytes linkedit_layout replicate offset_of
          RattleMini.Linker.Directory.places RattleMini.Linker.Directory.look_up
          RattleMini.Linker.Directory.same_item RattleMini.Linker.Directory.hash
          RattleMini.Linker.Directory.compare_items Rattle.base.specs.Item.child_id'
      echo "valid_$file = refl"
    } >> src/Image.antt
  done
  cat >> src/Image.antt <<SOURCE
pub exact : bytes_from_pieces pieces ≡ executable
exact = refl
pub preserved : contents (bytes_from_pieces pieces) ≡ contents signed
preserved = refl

pub checked : (launch : DarwinLaunch) (built : Built source ids hints $dest pieces)
    (valid : is_valid_launch $dest (macho hints $dest signed) launch ≡ true)
    → Contract $dest pieces signed launch built valid small preserved
checked launch built valid = compiled $dest pieces signed launch built valid small preserved
SOURCE
  echo 'pub mod Image' >>src/Lib.antt
  "$ANTT" check --no-cache --step-limit 400000000000 --memory-limit 256GiB src/Image.antt >image.log 2>&1 ||
    { cat image.log >&2; exit 1; }
  mv signed executable
}
if [[ -n $dest ]]; then check_apple; fi
chmod +x executable
mv executable "$output"
