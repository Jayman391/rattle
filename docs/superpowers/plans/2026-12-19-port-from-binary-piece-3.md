# Port From Binary, Piece 3 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Show that the port workflow does not depend on the source language: hello-world binaries in C, Rust, Fortran, Go, Python and Java are all evidence for one proved Rattle `hello`.

**Architecture:** A second example crate, `rattle/tools/port/example/hello/`, laid out like `example/cat/`. Its `runs/` holds the six sources, a `record.sh` and six recordings. The converter's `--threads` option (Task 1) admits the recordings that need `strace -f`.

**Tech Stack:** Python 3 standard library, POSIX shell, `strace`, gcc, rustc, gfortran, go, python3, a JDK, Rattle and AnTT under Bazel.

**Spec:** `docs/superpowers/specs/2026-12-19-port-from-binary-design.md`, "Piece 3".

## Global Constraints

- Without `--threads` the converter behaves exactly as before. `x86-model/x86-run/calls_check.sh` and `check.sh` are not edited.
- The spec is about the bytes written to descriptor 1 joined in order, and the status. It does not fix the number of `write` calls.
- Never weaken the spec to admit a recording. A language whose run does not fit is reported and left out.
- A refusal that a recording meets (a signal line, a split kept call) is brought to the user; the converter is not widened without their decision.
- Recording and the crate build run on the PC (WSL2 Ubuntu 22.04, native x86-64). The toolchains are installed there by the user. The crate build needs `rattle/build/rattle`.
- Every new file starts with the repo's copyright and SPDX header. Push only to the remote `mine`.

## Review Focus

1. **Kept calls from two threads** under `--threads`: refused. Tested in Task 1.
2. **A kept call split by another thread's line**: refused, not joined. Tested in Task 1.
3. **A signal line in a JVM or Go recording**: refused as unrecognised. Task 3 reports each one it meets.
4. **Output that differs by a byte** (Fortran's leading space, a missing newline): the build fails on that run. Task 5's planted variant covers it.
5. **A runtime that writes its text in several calls**: accepted by the spec. Task 4 adds a hand-written recording with a split write if no real one shows it.

---

### Task 1: `--threads` in the converter (Mac) — done

**Files:** `rattle/tools/port/port.py`, `rattle/tools/port/test_port.py`, `rattle/tools/port/README.md`, `skills/port/SKILL.md`

- [x] Tests `test_threads_*` (six), then `parse_run(text, keep, threads=False)` and the `--threads` option.
- [x] Run: `python3 -B -m unittest discover -s tools/port -p 'test_port.py'` from `rattle/`. Expected: 39 tests, OK.

### Task 2: Sources and `record.sh` (Mac to write, PC to run)

**Files:** Create `rattle/tools/port/example/hello/runs/{hello.c,hello.rs,hello.f90,hello.go,hello.py,Hello.java,record.sh}`

- [ ] Each source prints exactly `Hello, world!\n` (Fortran with an explicit format, `print '(a)'`).
- [ ] `record.sh` follows `example/cat/runs/record.sh`: guards for Linux x86-64 and each tool, refuses to overwrite, builds into a temporary folder, runs `strace -f -xx -s 200000 -o NAME.strace -- PROGRAM` for `c`, `rust`, `fortran`, `go`, `python`, `java`, checks each file has an `exited with 0` line, and prints each tool's version.
- [ ] Run on the PC. Expected: six `.strace` files, status 0.

### Task 3: Convert (PC or Mac)

- [ ] Run from `rattle/`: `python3 tools/port/port.py convert tools/port/example/hello/runs/*.strace --keep write:1 --threads --signals --module Runs --output tools/port/example/hello/proofs/Runs.antt`
- [ ] Expected: status 0 and six `NAME-calls`, each of whose written bytes join to `Hello, world!\n`. Report every refusal with its line; do not work around one.

### Task 4: The crate (PC, after the bootstrap and after `example/cat` builds)

**Files:** Create `rattle/tools/port/example/hello/{BUILD.bazel,src/main.rt,specs/Lib.antt,proofs/Lib.antt,proofs/Evidence.antt,README.md}`

- [ ] `specs/Lib.antt`: `Hello : List Exchange → ℕ → Type`, holding when the `sent` bytes of the exchanges on descriptor 1 join to the text and the status is 0.
- [ ] `src/main.rt`: write the text, retrying a short write; exit 0.
- [ ] `proofs/Evidence.antt`: one statement per recording, in the form `example/cat` settled on.
- [ ] Run: `bazel build //tools/port/example/hello:hello`. Expected: builds.

### Task 5: The variant that must not build, and the README (PC)

- [ ] `example/hello_planted/` with one byte of one recording changed, as `cat_planted`; extend `example/must_not_build.sh` to take the package name.
- [ ] `README.md` states each tool's version, what was recorded and what was verified.
- [ ] Run: `bazel test //tools/port/...` and `sh tools/port/example/must_not_build.sh`. Expected: both pass.
