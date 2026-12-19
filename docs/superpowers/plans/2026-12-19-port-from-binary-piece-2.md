# Port From Binary, Piece 2 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let `x86-run` record the system calls of the program it runs, in a text form that `rattle/tools/port/port.py` converts, so that a spec's evidence can come from the formal x86 model instead of `strace`.

**Architecture:** One new option, `--calls FILE`, in `x86-model/x86-run/X86Run/Run/Main.lean`. The file is opened before the program loads; each request the program makes is written as one line when its reply is handed to the guest, and the exit line is written when the first process ends. The converter gains one result form (a bare negative number). A shell script compares a model recording with a `strace` recording of the same run.

**Tech Stack:** Lean 4 (the toolchain in `x86-model/x86-run/lean-toolchain`, built with `lake`), POSIX shell, Python 3 standard library.

**Spec:** `docs/superpowers/specs/2026-12-19-port-from-binary-design.md`, "Piece 2" and "Decided after review". Decisions made with the user on 2026-12-19 are in Global Constraints below and override the spec where they differ.

## Global Constraints

- `--calls` changes nothing about what is sent to the host or handed back to the guest. With the option absent, the runner's behaviour is byte-for-byte what it was.
- Lean changes are confined to `x86-model/x86-run/X86Run/Run/Main.lean`. If something needed is not reachable from that file, stop and report what would be needed; do not edit another Lean file. The option's usage text and `x86-model/x86-run/README.md` may be edited wherever they live.
- `x86-model/x86-run/check.sh` is not edited. New Lean code passes its scan: none of `sorry`, `axiom`, `native_decide`, `unsafe`, `_unsafe_rec`, `implemented_by`.
- **A line records the reply the guest was given**, after the runner's substitutions in `handOut`, not the host's raw answer.
- **An error result is printed as a bare negative number** (`= -28`). No table of error names is added to Lean.
- **Nothing is skipped silently.** A request with no reply, an interrupted (`cut`) request, anything from a thread other than the first, and a successful `clone` are each written as a line that `port.py` refuses.
- **The file is opened in `begin`, before the program loads.** If it cannot be opened, the run stops before the guest starts.
- Everything except Task 1 runs on the PC (WSL2 Ubuntu 22.04, native x86-64, clone at `~/rattle`), and only after the compiler bootstrap there has ended: the Lean build would compete with it for memory. Task 1 runs on the Mac.
- Depends on piece 1's Tasks 1–2 (done). Task 6 also depends on piece 1's Tasks 4–5.
- Every new file starts with the repo's copyright and SPDX header. Commit after each task; push only to the remote `mine`, never to `origin`.

## Line format

One line per request, written when its reply is taken:

```
NAME(ARG, ARG, ...) = RESULT
```

- `NAME` is `Sysno.name` for a system call. Any other `Request` (`openMapping`, `readMapping`, `timeout`, `threadId`, …) is written as `model_KIND(...)`, so that the converter counts it among the dropped calls in its header.
- `Arg.value v` is a decimal number. `Arg.input bytes` is `"\xHH\xHH…"`, lower-case hex, every byte escaped. `Arg.output size` is the bytes of the matching entry of the reply's `outputs`, in the same quoted form (`""` when empty). `Arg.fault` is `NULL`. `Arg.fileOffset` is `<file>`.
- `RESULT` is the reply's result as a signed 64-bit decimal: a count, or `-e` for error number `e`.
- A request from a thread other than the first is prefixed `[pid N] `, where `N` is the thread's number.
- A request that ends without a reply, or is `cut`, is written `NAME(ARGS <unfinished ...>`.
- A successful `clone` is followed by a line `[pid N] +++ started +++`.
- At the end of the first process: `+++ exited with N +++`, or `+++ killed by SIG<number> +++`.

For `read` and `write` this must come out exactly as `strace -xx` prints them apart from column padding, for example `read(0, "\x68\x69", 131072) = 2`. Task 3 finds out whether the requests carry the arguments in that order.

## Review Focus

1. **A program that starts a second thread**: every line of that thread carries `[pid N]`, and the converter refuses the recording. Test in Task 5.
2. **A read interrupted by a signal**: written as `<unfinished ...>`, refused by the converter; never written as a completed call with a made-up result. Task 5 tests it with a run from `x86-user/examples` that takes a signal during a call, if one exists; if none does, the implementer's report says it was checked by reading the code only.
3. **`--calls` naming a path that cannot be created**: the run stops with a message before the guest runs, status nonzero, no partial output from the guest. Test in Task 5.
4. **A write that fails** (output to `/dev/full`): the line ends `= -28` and the converter gives `negsuc 27`. Tests in Tasks 1 and 5.
5. **The option absent**: `check.sh` passes unchanged, which is the evidence that nothing else moved. Task 4.

---

### Task 1: The converter accepts a bare negative result (Mac)

**Files:**
- Modify: `rattle/tools/port/port.py`, `rattle/tools/port/test_port.py`

- [ ] **Step 1: Write the failing tests.**

```python
def test_bare_error_number(self):
    text = FULL.replace("= -1 ENOSPC (No space left on device)", "= -28")
    self.assertEqual(port.parse_run(text, KEEP).calls[1], port.Call("write", 1, 2, b"hi", -28))

def test_bare_minus_one(self):
    # From the model, `= -1` is error number 1; strace always adds a name.
    text = FULL.replace("= -1 ENOSPC (No space left on device)", "= -1")
    self.assertEqual(port.parse_run(text, KEEP).calls[1].result, -1)
```

- [ ] **Step 2:** `python3 -B -m unittest discover -s rattle/tools/port -p 'test_port.py'`. Expected: the two new tests FAIL.
- [ ] **Step 3:** Let the result be `-1 ENAME (text)` (looked up in `LINUX_ERRNO`, as now) or any other signed decimal (taken as is). Nothing else changes.
- [ ] **Step 4:** Run the tests. Expected: PASS, 32 tests.
- [ ] **Step 5:** Commit: `port.py: accept a bare negative result`.

### Task 2: The runner builds on the PC, unchanged

No file in the repo changes. This is the baseline that every later check is compared with.

- [ ] **Step 1:** Confirm the bootstrap has ended (`~/bootstrap.exit` exists). If it is still running, wait; do not start a Lean build beside it.
- [ ] **Step 2:** Install `elan` in the home folder (no sudo). In `~/rattle/x86-model/x86-run`, run `BUILD_ONLY=1 ./check.sh`. Record wall time and peak memory. Expected: exit 0.
- [ ] **Step 3:** Run `./check.sh` in full. Expected: exit 0. If either step fails on an unchanged tree, stop and report the output: the PC cannot host piece 2 as it is.

### Task 3: Spike — what the requests look like (throwaway)

- [ ] **Step 1:** In a scratch copy of `Main.lean` (not committed), print each `w.request` in `handOut` with `IO.eprintln (repr …)` or the nearest thing that compiles, and run `printf 'hi' | .lake/build/bin/x86-run /bin/cat > /dev/null`.
- [ ] **Step 2:** Write down, in this plan under "Spike findings" below, the exact `Request` for `read(0, …)` and `write(1, …)`: which `Arg`s, in what order, whether the size appears as a value after the buffer, and what the reply's `outputs` holds for a read.
- [ ] **Step 3:** Discard the scratch change (`git checkout -- X86Run/Run/Main.lean`), confirm `git status` is clean.
- [ ] **Stop rule:** if `read` or `write` does not reach `handOut` as a `Request.syscall` with its buffer and size, stop and report what was seen. The line format above cannot be met from `Main.lean` and the design needs another look.

**Spike findings:** (run on the PC, 2026-12-19, `printf 'hi' | x86-run /bin/cat > /dev/null`, 38 requests: 23 system calls and 15 others)

- `read` reaches `handOut` as `Request.syscall read [value 0, output 131072, value 131072]`, not cut. The reply has `result = 2` and `outputs = [[104, 105]]`; at end of input, `result = 0` and `outputs = [[]]`.
- `write` reaches `handOut` as `Request.syscall write [value 1, input [104, 105], value 2]`, not cut. The reply has `result = 2` and `outputs = []`.
- The arguments are in the order of `strace` (descriptor, buffer, size); the size is a `value` after the buffer; a read's bytes are the one entry of the reply's `outputs`. The stop rule does not apply.
- Found later by `calls_check.sh`: the model starts a thread itself and only tells the host with a notice, so no `clone` request passes `loop`. `--calls` writes `[pid N] +++ started +++` at that notice.

### Task 4: `--calls FILE`

**Files:**
- Modify: `x86-model/x86-run/X86Run/Run/Main.lean`
- Modify: the usage text for `x86-run`'s options and the options list in `x86-model/x86-run/README.md`

**Interfaces — produces:**
- `Options.calls : String := ""`, parsed by `"--calls" :: file :: rest`.
- `def callLine (thread : Nat) (q : Request) (reply : Option SyscallReply) : String` — one line in the format above, without a trailing newline; `none` gives the `<unfinished ...>` form. A total, pure function: no `partial`, no `IO`.
- `def exitLine : ExitStatus → Option String` — the `+++ … +++` line; `none` for `.replaced`.
- A section variable `(calls : Option IO.FS.Handle)` beside `lines`, `none` when the option is absent.

- [ ] **Step 1:** Add the option and open the file in `begin` with `IO.FS.Handle.mk file .write` before `Linux.load`. A failure is `die s!"cannot write the calls to {file}"`.
- [ ] **Step 2:** Write `callLine` and `exitLine`. Where the spike showed the arguments in another order than `strace` prints them for `read` and `write`, `callLine` puts them in `strace`'s order for those two calls only, and says so in a comment.
- [ ] **Step 3:** In `handOut`, write the line where the reply is accepted. `give` currently keeps only the new state from `replies.findSome? (x.receive w.thread w.request)`; keep the accepted reply as well, so that the line shows what the guest was given. Where no reply fits and the thread is in `execve`, and where a request leaves `handOut` without a reply, write the `<unfinished ...>` form. Each write is followed by a flush.
- [ ] **Step 4:** After a successful `clone` in `loop`, write the `+++ started +++` line. In `runProcess`, write `exitLine` in `finish`, before `Outside.finish`.
- [ ] **Step 5:** `BUILD_ONLY=1 ./check.sh`. Expected: exit 0 (builds with `--wfail`, scan clean).
- [ ] **Step 6:** `./check.sh` in full, with no `--calls` anywhere. Expected: exit 0, as in Task 2.
- [ ] **Step 7:** `printf 'hi' | .lake/build/bin/x86-run --calls /tmp/model.calls /bin/cat > /dev/null; grep -E '^(read|write)\((0|1),|^\+\+\+' /tmp/model.calls`. Expected exactly:

```
read(0, "\x68\x69", 131072) = 2
write(1, "\x68\x69", 2) = 2
read(0, "", 131072) = 0
+++ exited with 0 +++
```

- [ ] **Step 8:** Commit: `x86-run: --calls records the program's system calls`.

### Task 5: The comparison test

**Files:**
- Create: `x86-model/x86-run/calls_check.sh`

- [ ] **Step 1:** Write the script. It requires `Linux x86_64` as `check.sh` does, builds with `lake build --wfail`, repeats `check.sh`'s scan line for the forbidden words, and then for each case records the same command twice — `strace -xx -s 200000 -o native.strace -- cat` and `x86-run --calls model.strace cat` — converts each with `python3 ../../rattle/tools/port/port.py convert FILE --keep read:0,write:1 --module Runs --output OUT`, and requires the two outputs to be identical once the lines before `mod Runs` are removed and the run name is made the same (give both files the same stem in two folders). Cases:
  - `small`: input `printf 'hello\n'`, output to a pipe.
  - `empty`: input `printf ''`, output to a pipe.
  - `full`: input `printf 'hi'`, output `/dev/full`; both runs exit 1.
  It then checks two refusals:
  - a program from `../x86-user/examples` that starts a thread, run with `--calls`: `port.py` exits 1 and its message contains `more than one process`. (If no example starts a thread, compile a ten-line C program with `pthread_create` in the script, as `check.sh` compiles its test kernel.)
  - `x86-run --calls /nonexistent/dir/calls cat </dev/null`: nonzero status and no output on standard output.
- [ ] **Step 2:** Run `./calls_check.sh`. Expected: exit 0, no `differs` output.
- [ ] **Step 3:** Break it on purpose: in a scratch edit make `callLine` print the size one too large for `write`, rebuild, run the script. Expected: exit 1 naming `small`. Discard the edit, rebuild, run again. Expected: exit 0.
- [ ] **Step 4:** Commit: `x86-run: check --calls against strace`.

### Task 6: A model recording in the example

Depends on piece 1's example crate (`rattle/tools/port/example/cat`, its Tasks 4–5).

**Files:**
- Create: `rattle/tools/port/example/cat/runs/model-small.strace`
- Modify: `rattle/tools/port/example/cat/runs/record.sh`, `proofs/Runs.antt` (regenerated), `proofs/Evidence.antt`, `README.md`; and `rattle/tools/port/example/cat_planted/proofs/Runs.antt` (regenerated, with its one changed byte put back)

- [ ] **Step 1:** Add to `record.sh` an optional last step, taken when `X86_RUN` names the runner: `printf 'hello\n' | $X86_RUN --calls model-small.strace cat | cat > /dev/null`. Run it; commit the file.
- [ ] **Step 2:** Regenerate `proofs/Runs.antt` from all four recordings. Add `model-small-ends` and `model-small-always` to `Evidence.antt`; their proofs are those of `small` with the names changed.
- [ ] **Step 3:** On the PC, `bazel test //tools/port/example/cat:all` and `tools/port/example/must_not_build.sh`. Expected: both pass.
- [ ] **Step 4:** In the example's README, say which recording came from the model and that its calls match `small` from `strace`.
- [ ] **Step 5:** Commit: `Port example: a recording made on the x86 model`.

### Task 7: Documents

**Files:**
- Modify: `x86-model/x86-run/README.md`, `skills/port/SKILL.md` (if piece 1's Task 7 has created it), `rattle/tools/port/README.md`

- [ ] **Step 1:** `x86-run`'s README: the option in the options list; one sentence replacing "does not say what the host is asked or what it answers" with what `--calls` writes; and, where the README lists what is trusted, that the recording is written by `Run/Main`, which is trusted code, and shows the reply the guest was given.
- [ ] **Step 2:** The skill's recording step gains the model as a second source, with its limits: one thread, one process, native x86-64 Linux 6.7 or later.
- [ ] **Step 3:** `rattle/tools/port/README.md`: the bare negative result form, and how to run `calls_check.sh`.
- [ ] **Step 4:** Commit: `Document --calls`.
