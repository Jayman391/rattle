#!/bin/sh
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
# Records a hello world in six languages with strace -f: c, rust, fortran, go, python and java.
# Run it in an empty folder on native x86-64 Linux; it builds there and writes one NAME.strace per language.
set -eu
src=$(cd "$(dirname "$0")" && pwd)
[ "$(uname -sm)" = "Linux x86_64" ] || { echo "Record on native x86-64 Linux." >&2; exit 1; }
for tool in strace cc rustc gfortran go python3 javac java; do
  command -v "$tool" > /dev/null || { echo "$tool is needed." >&2; exit 1; }
done
names="c rust fortran go python java"
for f in $names; do
  [ ! -e "$f.strace" ] || { echo "$f.strace exists; run this in an empty folder." >&2; exit 1; }
done

mkdir build
cc -o build/c "$src/hello.c"
rustc -o build/rust "$src/hello.rs"
gfortran -o build/fortran "$src/hello.f90"
go build -o build/go "$src/hello.go"
javac -d build "$src/Hello.java"

# Output is a pipe. -f follows threads: Java runs main on a second thread, and Go starts several.
record() { name=$1; shift; strace -f -xx -s 200000 -o "$name.strace" -- "$@" | cat > /dev/null; }
record c build/c
record rust build/rust
record fortran build/fortran
record go build/go
record python python3 "$src/hello.py"
record java java -cp build Hello

# A pipeline hides strace's own failure (no pipefail in sh), so check the recordings.
for f in $names; do
  [ -s "$f.strace" ] || { echo "$f.strace is missing or empty." >&2; exit 1; }
  grep -qF -- '+++ exited with 0 +++' "$f.strace" || { echo "$f.strace lacks an exit with 0." >&2; exit 1; }
  grep -qF -- '\x48\x65\x6c\x6c\x6f' "$f.strace" || { echo "$f.strace lacks the text." >&2; exit 1; }
done

cc --version | head -1
rustc --version
gfortran --version | head -1
go version
python3 --version
java -version 2>&1 | head -1
strace -V | head -1
uname -m
grep '^PRETTY_NAME=' /etc/os-release 2> /dev/null || true
