#!/bin/sh
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
# cat_planted is cat with one byte of a recorded write changed, so the recording no longer meets the spec.
# Succeeds only if its build fails and the output names Evidence; a build that succeeds or fails elsewhere is a failure.
# BAZEL names the build tool (default bazel).
set -eu
cd "$(dirname "$0")"
status=0
out=$("${BAZEL:-bazel}" build --curses=no --noshow_progress //tools/port/example/cat_planted:cat 2>&1) || status=$?
if [ "$status" = 0 ]; then
  printf '%s\n' "$out"
  echo "must_not_build: the planted recording built." >&2
  exit 1
fi
if [ "$status" != 1 ]; then
  printf '%s\n' "$out"
  echo "must_not_build: bazel exited with status $status, not 1 (build failed)." >&2
  exit 1
fi
# ponytail: substring match until the real error format has been seen on a build; tighten it then.
case $out in
  *Evidence*) exit 0 ;;
esac
printf '%s\n' "$out"
echo "must_not_build: the build failed without naming Evidence." >&2
exit 1
