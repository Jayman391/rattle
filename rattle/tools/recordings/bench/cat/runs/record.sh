#!/bin/sh
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
# Records GNU cat three times with strace: empty input, "hello\n", and "hi" with output to /dev/full.
# Run it in an empty folder on native x86-64 Linux with strace installed; it writes empty.strace, small.strace and full.strace there.
set -eu
[ "$(uname -sm)" = "Linux x86_64" ] || { echo "Record on native x86-64 Linux." >&2; exit 1; }
command -v strace > /dev/null || { echo "strace is needed." >&2; exit 1; }
for f in empty small full; do
  [ ! -e "$f.strace" ] || { echo "$f.strace exists; run this in an empty folder." >&2; exit 1; }
done

# Input and output are pipes, except that full writes to /dev/full.
printf '' | strace -xx -s 200000 -o empty.strace -- cat | cat > /dev/null
printf 'hello\n' | strace -xx -s 200000 -o small.strace -- cat | cat > /dev/null
status=0
printf 'hi' | strace -xx -s 200000 -o full.strace -- cat > /dev/full || status=$?  # cat fails with ENOSPC
[ "$status" = 1 ] || { echo "cat exited with $status on /dev/full, not 1." >&2; exit 1; }

# A pipeline hides strace's own failure (no pipefail in sh), so check the recordings.
need() { grep -qF -- "$2" "$1" || { echo "$1 lacks: $2" >&2; exit 1; }; }
for f in empty small full; do
  [ -s "$f.strace" ] || { echo "$f.strace is missing or empty." >&2; exit 1; }
done
need empty.strace '+++ exited with 0 +++'
need small.strace '+++ exited with 0 +++'
need full.strace '= -1 ENOSPC'
need full.strace '+++ exited with 1 +++'

version=$(cat --version | head -1)
case $version in "cat (GNU coreutils)"*) ;; *) echo "not GNU cat: $version" >&2; exit 1 ;; esac
echo "$version"
uname -m
strace -V | head -1
grep '^PRETTY_NAME=' /etc/os-release 2> /dev/null || true
