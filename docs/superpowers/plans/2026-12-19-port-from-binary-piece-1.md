# Port From Binary, Piece 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn `strace` recordings of a Linux binary into AnTT values that a draft Rattle spec is checked against, with a skill for the session and a checked-in port of GNU `cat`.

**Architecture:** A single-file Python converter (`rattle/tools/port/port.py`) turns `strace -xx` text into an AnTT module of `List Exchange` values. A port is an ordinary Rattle crate whose `proofs/Evidence.antt` states that the spec holds of each recorded run, so the crate's normal build is the check. A skill describes the session; the `cat` example exercises all of it.

**Tech Stack:** Python 3 standard library, AnTT, Rattle, Bazel (`sh_test`, `program_test`), Docker.

**Spec:** `docs/superpowers/specs/2026-12-19-port-from-binary-design.md`. Piece 2 (`--calls` on `x86-run`) is not in this plan; see "Piece 2" at the end.

## Global Constraints

- No change to the compiler, the logic, `std`, or any existing test. Everything new is under `rattle/tools/port/` and `skills/port/`, plus one row in `AGENTS.md`.
- `port.py` uses the Python 3 standard library only and must run on macOS and Linux. It must not use Python's `errno` module (its numbers are the host's, not Linux's).
- Never weaken a contract, and never add `proved = False`, `unproved` or `axioms`, to get a build to pass.
- Read `skills/rattle/SKILL.md` and `skills/antt/SKILL.md` before writing any `.rt` or `.antt`.
- Every new file starts with the repo's two-line copyright and SPDX header, in that file type's comment syntax.
- Two machines are used. The **Mac** (arm64) runs the converter and its unit tests, including `bazel test //tools/port:port_test` with `USE_BAZEL_VERSION=9.3.3`. The **PC** (WSL2 Ubuntu 22.04, native x86-64, clone at `~/rattle`) makes the recordings and builds every Rattle crate; "the build machine" below means the PC, and Bazel commands are run from `~/rattle/rattle` there. `strace` records nothing under x86-64 emulation on the Mac, and the Mac has no compiler.
- Commit after each task. Do not push.

## Review Focus

1. **A recording with strace's column padding** (`write(1, "..", 5)     = 5`): parsed the same as without it. Test in Task 1.
2. **An error name the converter does not know** (say `EDQUOT`): refused by name, never guessed. Test in Task 2.
3. **A call on a kept name but another descriptor** (`read(3, …)` from the loader, `write(2, …)` to standard error): dropped and counted in the header, not kept. Test in Task 1.
4. **A recording file whose stem is not a usable AnTT name** (`My Run.strace`): refused with a message naming the file. Test in Task 2.
5. **A recording with no exit line** (strace was killed): refused. Test in Task 2.

---

### Task 0: Build environment (no deliverable in the repo)

Changed 2026-12-19: this runs on the PC, not in Docker on the Mac. The bootstrap was started there at 15:05 with 13 GB of memory and 24 GB of swap (the README asks for 32 GiB), with the user's own services stopped for its duration.

- [x] **Step 1:** Clone at `~/rattle` (commit `3237c1496`), rustup with the pinned toolchain, `./bootstrap.sh` started with a log at `~/bootstrap.log`.
- [ ] **Step 2:** `~/rattle/rattle/build/rattle` exists and `~/bootstrap.exit` records status 0. If the build was killed for memory or disk, stop and report; do not retry with other settings.
- [ ] **Step 3:** Install Bazelisk as `bazel` in the home folder (the repo pins 9.3.1), fetch this branch from the user's fork, and run `bazel test //tests/programs/cat:all`. Expected: PASS. If it fails, stop and report the output.
- [ ] **Step 4:** `bazel test //tools/port:port_test`. Expected: PASS (it already passes on the Mac).

### Task 1: Converter, parsing and output

**Files:**
- Create: `rattle/tools/port/port.py`
- Create: `rattle/tools/port/test_port.py`

**Interfaces — produces:**
- `class Refusal(Exception)`
- `Call = namedtuple("Call", "name fd size data result")` — `data: bytes`; `result: int`, the count, or `-e` for Linux error number `e`.
- `Run = namedtuple("Run", "calls status dropped")` — `calls: list[Call]`, `status: int`, `dropped: dict[str, int]` keyed by call name.
- `parse_keep(text: str) -> list[tuple[str, int | None]]` — `"read:0,write:1"` → `[("read", 0), ("write", 1)]`; a bare name keeps every descriptor.
- `parse_run(text: str, keep) -> Run`
- `emit(module: str, runs: list[tuple[str, Run]], header: list[str]) -> str`

- [ ] **Step 1: Write the failing tests** in `test_port.py` (`unittest`), using this recording as `SMALL`:

```
read(3, "\x7f\x45", 832) = 2
read(0, "\x68\x69", 131072)             = 2
write(1, "\x68\x69", 2)                 = 2
read(0, "", 131072)                     = 0
+++ exited with 0 +++
```

and this as `FULL`:

```
read(0, "\x68\x69", 131072)             = 2
write(1, "\x68\x69", 2)                 = -1 ENOSPC (No space left on device)
write(2, "\x63", 1)                     = 1
+++ exited with 1 +++
```

```python
KEEP = port.parse_keep("read:0,write:1")

def test_small(self):
    run = port.parse_run(SMALL, KEEP)
    self.assertEqual(run.calls, [
        port.Call("read", 0, 131072, b"hi", 2),
        port.Call("write", 1, 2, b"hi", 2),
        port.Call("read", 0, 131072, b"", 0)])
    self.assertEqual(run.status, 0)
    self.assertEqual(run.dropped, {"read": 1})

def test_failure(self):
    run = port.parse_run(FULL, KEEP)
    self.assertEqual(run.calls[1], port.Call("write", 1, 2, b"hi", -28))
    self.assertEqual((run.status, run.dropped), (1, {"write": 1}))

def test_emit(self):
    text = port.emit("Runs", [("small", port.parse_run(SMALL, KEEP))], ["-- header"])
    self.assertEqual(text, EXPECTED_SMALL)
```

`EXPECTED_SMALL` is the exact text below (the spec's encodings: `read` receives, `write` sends, end of input is `received = [ [] ]`, error `e` is `negsuc (e - 1)`):

```antt
-- Copyright 2026 Anthropic PBC
-- SPDX-License-Identifier: Apache-2.0

-- Generated by rattle/tools/port/port.py. Do not edit.
-- header
from RattleGenerated.Prelude use ThisTarget
mod Runs ⦃this_target : ThisTarget⦄ where

from Prim.Native.Nat use ℕ
from Rattle.std.specs.System.Io use Exchange
from RattleIntegers.Integer use negsuc, pos
from std.List use List, [], ◌∷◌

abbrev pub small-calls : List Exchange
small-calls = [
  record { request = record { name = "read"; arguments = [ 0, 131072 ]; sent = [] }; received = [ [ 104, 105 ] ]; result = pos 2 },
  record { request = record { name = "write"; arguments = [ 1, 2 ]; sent = [ [ 104, 105 ] ] }; received = []; result = pos 2 },
  record { request = record { name = "read"; arguments = [ 0, 131072 ]; sent = [] }; received = [ [] ]; result = pos 0 },
]

abbrev pub small-status : ℕ
small-status = 0
```

Add one assertion that a `Call("write", 1, 2, b"hi", -28)` is emitted with `result = negsuc 27`.

- [ ] **Step 2:** Run `python3 -m unittest rattle/tools/port/test_port.py`. Expected: FAIL, no module `port`.
- [ ] **Step 3: Implement** the names above in `port.py`. One regular expression per line shape is enough: a call line is `NAME(FD, "HEX"[...], SIZE) <spaces>= RESULT[ ENAME (text)]`; the exit line is `+++ exited with N +++`. Error names are looked up in a table in the file:

```python
# ponytail: only the errors read and write return; add a name when a recording needs it.
LINUX_ERRNO = {"EINTR": 4, "EIO": 5, "EBADF": 9, "EAGAIN": 11, "EFAULT": 14, "EISDIR": 21,
               "EINVAL": 22, "EFBIG": 27, "ENOSPC": 28, "EPIPE": 32, "ECONNRESET": 104}
```

A line for a call that is not kept is counted in `dropped` without being parsed further, so unknown call shapes never break a run.

- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5:** The module header syntax in `EXPECTED_SMALL` (the `mod … where` line, list and record literals) is copied from `rattle/tests/programs/cat/proofs/Guarantee.antt` and is not yet checked by AnTT. Task 4 checks it; if AnTT wants another form, change `emit` and `EXPECTED_SMALL` together there.
- [ ] **Step 6:** Commit: `Add port.py: strace recording to AnTT calls`.

### Task 2: Converter, refusals and command line

**Files:**
- Modify: `rattle/tools/port/port.py`, `rattle/tools/port/test_port.py`
- Create: `rattle/tools/port/BUILD.bazel`, `rattle/tools/port/port_test.sh`

**Interfaces — produces:** `main(argv: list[str]) -> int`, used as
`port.py convert RUN.strace... --keep read:0,write:1 --module Runs --output proofs/Runs.antt`.
Exit status 0 on success; on a `Refusal`, the message on standard error as `port: MESSAGE` and status 1, with no output file written.

- [ ] **Step 1: Write the failing tests.** Each asserts `Refusal` from `parse_run` (or from `main` for the last two) and that the message contains the quoted words:

| Test | Input | Message contains |
|---|---|---|
| `test_refuses_other_process` | a line starting `1234 read(` (strace `-f` output) | `more than one process` |
| `test_refuses_unfinished` | `read(0,  <unfinished ...>` | `unfinished` |
| `test_refuses_resumed` | `<... read resumed>` | `unfinished` |
| `test_refuses_signal` | `+++ killed by SIGKILL +++` | `killed by SIGKILL` |
| `test_refuses_cut_buffer` | `write(1, "\x68"..., 2) = 2` | `cut short` and `-s` |
| `test_refuses_unknown_error` | `write(1, "\x68", 1) = -1 EDQUOT (x)` | `EDQUOT` |
| `test_refuses_no_exit` | `SMALL` without its last line | `no exit line` |
| `test_refuses_unsupported_kept_call` | `keep = parse_keep("openat")` on a run with an `openat(` line | `openat` |
| `test_refuses_bad_name` | `main` given a file `My Run.strace` | `My Run` |
| `test_header` | `main` on a temp file `small.strace` | output's header lists `small.strace`, its SHA-256, `--keep read:0,write:1`, and `dropped: read 1` |

Run names are the file stem and must match `[a-z][a-z0-9-]*`.

- [ ] **Step 2:** Run the tests. Expected: the ten new tests FAIL.
- [ ] **Step 3: Implement** the refusals and `main` (`argparse`). Supported kept calls are `read` and `write` only.
- [ ] **Step 4:** Run the tests. Expected: PASS.
- [ ] **Step 5:** Add the Bazel wrapper, following `rattle/tools/float-constants/tests/BUILD.bazel`: an `sh_test` named `port_test`, `size = "small"`, `srcs = ["port_test.sh"]`, `data = ["port.py", "test_port.py"]`. The script is `exec python3 -m unittest discover -s "$(dirname "$0")" -p 'test_port.py'`.
- [ ] **Step 6:** `USE_BAZEL_VERSION=9.3.3 bazel test //tools/port:port_test` from `rattle/` on the Mac. Expected: PASS. (Done: 22 tests.)
- [ ] **Step 7:** Commit: `port.py: refusals, command line, Bazel test`.

### Task 3: Recordings of GNU cat

**Files:**
- Create: `rattle/tools/port/example/cat/runs/{empty,small,full}.strace`
- Create: `rattle/tools/port/example/cat/runs/record.sh`

- [ ] **Step 1:** Write `record.sh`. Run in an empty folder on native x86-64 Linux with `strace` installed, it writes three recordings with `strace -xx -s 200000 -o FILE -- cat`:
  - `empty`: `printf '' |` (so the input is a pipe), output `| cat >/dev/null`.
  - `small`: `printf 'hello\n' |`, output `| cat >/dev/null`.
  - `full`: `printf 'hi' |`, output `> /dev/full`.
  It then prints `cat --version | head -1` and `uname -m`.
- [ ] **Step 2:** Run it on the PC and copy the three files into `runs/`. (Recorded 2026-12-19 into `~/cat-runs` on the PC: GNU coreutils 8.32, Ubuntu 22.04.3, strace 5.16, x86_64; sha256 `0f5b2189…` empty, `871c8907…` small, `a3693a9c…` full. Kept calls: 1, 3 and 2.) Expected: `small.strace` contains `read(0, "\x68\x65\x6c\x6c\x6f\x0a", 131072) = 6`; `full.strace` contains `= -1 ENOSPC` and `+++ exited with 1 +++`; `uname -m` is `x86_64`. Record the `cat` version printed; the example's README names it.
- [ ] **Step 3:** Add a test `test_recorded_runs` to `test_port.py`: `parse_run` with `read:0,write:1` on each file gives 1, 3 and 2 calls and statuses 0, 0 and 1.
- [ ] **Step 4:** Run the unit tests. Expected: PASS.
- [ ] **Step 5:** Commit: `Record GNU cat for the port example`.

### Task 4: The spec and its evidence (starts with the spike)

**Files:**
- Create: `rattle/tools/port/example/cat/BUILD.bazel`
- Create: `rattle/tools/port/example/cat/specs/Lib.antt`
- Create: `rattle/tools/port/example/cat/proofs/{Lib,Runs,Evidence}.antt`
- Create: `rattle/tools/port/example/cat/src/main.rt` (stub in this task)

**Interfaces:**
- Consumes: `port.py convert` (Task 2); the recordings (Task 3).
- Produces: Bazel target `//tools/port/example/cat:cat`; `specs` with `buffer`, `Copying`, `Exits` and the other names of `rattle/tests/programs/cat/specs/Lib.antt`; `Runs.{empty,small,full}-{calls,status}`; in `Evidence`, `AtEachCall` and `{empty,small,full}-{ends,always}`.

- [ ] **Step 1:** Copy `rattle/tests/programs/cat/specs/Lib.antt` and change only the bound. This is the spec's one new statement:

```antt
-- The size GNU cat asks for in each read, taken from the recordings.
abbrev pub buffer : ℕ
buffer = 131072
```

and `Copying` ends in `length waiting ≤ buffer`.

- [ ] **Step 2:** Generate `proofs/Runs.antt`:
  `python3 tools/port/port.py convert tools/port/example/cat/runs/*.strace --keep read:0,write:1 --module Runs --output tools/port/example/cat/proofs/Runs.antt`
- [ ] **Step 3:** `BUILD.bazel` is `rattle/tests/programs/cat/BUILD.bazel` unchanged (`program_test`, `name = "cat"`). `proofs/Lib.antt` declares `mod Runs` and `mod Evidence`. `src/main.rt` is a stub `main` with no IO contract, so the crate builds before the program exists. If a stub cannot build in a proved crate, put specs and evidence in a second small crate beside this one and say so in the README (the design's fallback).
- [ ] **Step 4 (the spike):** In `Evidence.antt`, define

```antt
-- `Claim` holds of every prefix of `calls`, as an `always io` clause requires.
AtEachCall : (List Exchange → Type 0) → List Exchange → Type 0
```

by recursion on the list, and prove only `small-ends : specs.Exits Runs.small-status Runs.small-calls` and `small-always : AtEachCall specs.Copying Runs.small-calls`. Witnesses are written out; parts that compute are `refl`. Run `bazel run //tools/port/example/cat:cat.dev`.
  **Stop rule:** if the two proofs for `small` together take more than about twenty lines, or do not check after honest effort, stop and report what was needed. Do not continue to Step 5.
- [ ] **Step 5:** Prove the same two statements for `empty` and `full`. `full-ends` is the `HasFailed` side with `error = 27`.
- [ ] **Step 6:** `bazel build //tools/port/example/cat:cat`. Expected: exit 0.
- [ ] **Step 7:** Commit: `Port example: GNU cat's spec, checked against three recordings`.

### Task 5: The Rattle program and its proofs

**Files:**
- Modify: `rattle/tools/port/example/cat/src/main.rt`
- Modify: `rattle/tools/port/example/cat/proofs/Lib.antt`
- Create: `rattle/tools/port/example/cat/proofs/{Invariants,Events}.antt`

- [ ] **Step 1:** Copy `src/main.rt`, `proofs/Invariants.antt`, `proofs/Events.antt` and the body of `proofs/Lib.antt` from `rattle/tests/programs/cat`, keeping this crate's `mod Runs` and `mod Evidence`. Do not copy `Guarantee.antt`. Replace each `4096` with `131072` (`src/main.rt` lines 15 and 31; `Invariants.antt` 15 and 18; `Lib.antt` 44; `Events.antt` 78, 83, 149). The program reads with a 131,072-byte buffer, as GNU `cat` does.
- [ ] **Step 2:** `bazel run //tools/port/example/cat:cat.dev` and close whatever goals the larger constant opens, following the `rattle` skill.
- [ ] **Step 3:** `bazel test //tools/port/example/cat:all`. Expected: PASS (proved, and the program copies its test input).
- [ ] **Step 4:** Commit: `Port example: cat in Rattle, proved against the recorded spec`.

### Task 6: A recording that must not build

**Files:**
- Create: `rattle/tools/port/example/cat_planted/` — `BUILD.bazel`, `proofs/Runs.antt`, and symlinks `src`, `specs`, `proofs/{Lib,Evidence,Invariants,Events}.antt` to `../cat/…`
- Create: `rattle/tools/port/example/must_not_build.sh`

- [ ] **Step 1:** `cat_planted/proofs/Runs.antt` is `cat`'s with one byte of `small`'s `write` changed (`104` → `105`). Its `BUILD.bazel` is `cat`'s with `tags = ["manual"]`, so `bazel test //...` skips it.
- [ ] **Step 2:** `must_not_build.sh` runs `bazel build //tools/port/example/cat_planted:cat`, and exits 0 only if that build fails and its output names `Evidence`. A failure anywhere else, or a success, is exit 1 with the output shown.
- [ ] **Step 3:** Run it on the build machine. Expected: exit 0. Then temporarily restore the byte and run again. Expected: exit 1. Put the changed byte back.
- [ ] **Step 4:** Commit: `Port example: a planted recording that the build refuses`.

### Task 7: The skill and the documents

**Files:**
- Create: `skills/port/SKILL.md`
- Create: `rattle/tools/port/README.md`, `rattle/tools/port/example/cat/README.md`
- Modify: `AGENTS.md` (one table row)

- [ ] **Step 1:** Write `skills/port/SKILL.md` with front matter `name: port`, a `description` saying when to use it, `license: Apache-2.0`, and the design's eight steps. Add what the recordings taught: record on a machine where `strace` works natively and say which; a descriptor number alone can keep calls that are not the program's (the loader's `read(1, …)` when output is closed); `LINUX_ERRNO` grows by hand. It links to the `rattle` and `antt` skills and does not repeat them.
- [ ] **Step 2:** `rattle/tools/port/README.md`: what the tool is for, the `convert` command, what is refused, how to run the tests (`python3 -m unittest`, `bazel test //tools/port/...`, `example/must_not_build.sh`).
- [ ] **Step 3:** `example/cat/README.md`: the binary recorded (the GNU coreutils version and Ubuntu release that `record.sh` printed, x86-64), the three runs, the `--keep` list, and under "Not covered": closed output (exits 1 with no kept call), copying between regular files (`copy_file_range` only), and the bound itself (taken from the read size; no recording is longer than a few bytes).
- [ ] **Step 4:** Add to the table in `AGENTS.md`: `| A Rattle port of an existing Linux binary | [skills/port/SKILL.md](skills/port/SKILL.md), then the two above |`.
- [ ] **Step 5:** Run every check once more: unit tests on the Mac; on the build machine `bazel test //tools/port/...` and `tools/port/example/must_not_build.sh`. Expected: all pass.
- [ ] **Step 6:** Commit: `Add the port skill and its documents`.

---

## Piece 2 (not planned here)

Decided, for its own plan when a native x86-64 Linux host is available: add `calls : Option String` to `Options` in `x86-model/x86-run/X86Run/Run/Main.lean`, parsed as `--calls FILE`; write one line per call from `handOut`, where the request (`w.request`, with its `.input` bytes) and the host's reply (`SyscallReply.result`, `.outputs`) are both in scope; print values as decimals and buffers as `"\xHH…"`; print the exit line when the first process ends. Change only that file and add a test script beside `check.sh`.
