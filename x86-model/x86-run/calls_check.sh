#!/bin/sh
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
# Records the system calls of cat with strace and with x86-run --calls, converts both with port.py and requires the same result.
# Also checks that a run with threads and an unwritable --calls file are refused.
set -e
[ "$(uname -sm)" = "Linux x86_64" ] || { echo "The runner needs x86-64 Linux."; exit 1; }
cd "$(dirname "$0")"
lake build --wfail
if grep -nwE "sorry|axiom|native_decide|unsafe|_unsafe_rec|implemented_by" -r X86Run X86Run.lean; then exit 1; fi
if grep -nwE "extern|csimp" -r X86Run/Boot X86Run/Fast; then exit 1; fi
runner=$PWD/.lake/build/bin/x86-run examples=$PWD/../x86-user/examples port=$PWD/../../rattle/tools/port/port.py
cat=$(command -v cat)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/native" "$tmp/model"

convert() { python3 "$port" convert "$1" --keep read:0,write:1 --module Runs --output "$2"; }

# Records $1 with input $2 (for printf %b) and output to a pipe, or to the file $3.
same() {
  name=$1 native=0 model=0
  if [ -z "$3" ]; then
    printf %b "$2" | strace -xx -s 200000 -o "$tmp/native/$name.strace" -- "$cat" | "$cat" > /dev/null
    printf %b "$2" | "$runner" --calls "$tmp/model/$name.strace" "$cat" | "$cat" > /dev/null
  else
    printf %b "$2" | strace -xx -s 200000 -o "$tmp/native/$name.strace" -- "$cat" > "$3" || native=$?
    printf %b "$2" | "$runner" --calls "$tmp/model/$name.strace" "$cat" > "$3" || model=$?
    [ "$native $model" = "1 1" ] || { echo "differs: $name: exit statuses $native and $model, not 1 and 1"; exit 1; }
  fi
  for side in native model; do
    convert "$tmp/$side/$name.strace" "$tmp/$side/$name.out" || { echo "differs: $name: the converter refused the $side recording"; exit 1; }
    sed -n '/^mod Runs/,$p' "$tmp/$side/$name.out" > "$tmp/$side/$name.mod"  # the lines before it name the source
  done
  cmp -s "$tmp/native/$name.mod" "$tmp/model/$name.mod" && return
  echo "differs: $name"
  diff "$tmp/native/$name.mod" "$tmp/model/$name.mod" || true
  exit 1
}

same small 'hello\n'
same empty ''
same full hi /dev/full

# More than one process is refused by the converter.
"$runner" --calls "$tmp/threads.strace" "$examples/threads" > /dev/null
if msg=$(convert "$tmp/threads.strace" "$tmp/threads.out" 2>&1); then echo "differs: threads: the converter took it"; exit 1; fi
case $msg in *"more than one process"*) ;; *) echo "differs: threads: $msg"; exit 1 ;; esac

# An unwritable --calls file fails without output.
if out=$("$runner" --calls /nonexistent/dir/calls "$cat" < /dev/null 2> /dev/null); then echo "differs: unwritable calls file: status 0"; exit 1; fi
[ -z "$out" ] || { echo "differs: unwritable calls file: output: $out"; exit 1; }
echo ok
