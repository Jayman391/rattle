#!/usr/bin/env bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0
# Usage: build.sh LOG TARGET [bazel args...]
# Runs "bazel build TARGET ...", appends "UTC-time<TAB>seconds<TAB>exit-status<TAB>TARGET" to LOG and returns bazel's status.
# BAZEL in the environment replaces the bazel command (the test uses it).
set -euo pipefail
log=$1 target=$2
shift 2
start=$(date +%s)
status=0
${BAZEL:-bazel} build "$target" "$@" || status=$?
printf '%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" $(($(date +%s) - start)) "$status" "$target" >> "$log"
exit "$status"
